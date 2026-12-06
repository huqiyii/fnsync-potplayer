// Native PotPlayer playback statistics extension for flynas / fnOS Media.
// No standalone process is used. Authentication and HTTP run on a host thread.
const string CONFIG_NAME = "FnSync.json";
const string API = "/v/api/v1/";
const uint SYNC_INTERVAL_MS = 15000;
const uint INDEX_LIFETIME_MS = 1800000;
const uint RETRY_DELAY_MS = 60000;
const uint SEEK_BATCH_MS = 800;
// Public web-client signing constants used by the fnOS Media protocol.
const string AUTH_PREFIX = "NDzZTVxnRKP8Z0jXg1VAMonaG8akvh";
const string MEDIA_CLIENT_ID = "16CCEB3D-AB42-077D-36A1-F355324E4237";

class Position {
    string relativePath;
    int positionMs;
    int durationMs;
    bool restore;
    uint generation;
    bool userSeek;

    Position() {}
    Position(const string &in name, int position, int duration, bool fetchResume = false, uint session = 0) {
        relativePath = name;
        positionMs = position;
        durationMs = duration;
        restore = fetchResume;
        generation = session;
    }
}

class Media {
    string path;
    string itemId;
    string mediaId;
}

string serverUrl;
string username;
string passwordHash;
string sourcePrefix;
string nasRoot;
bool debugLog = false;
bool enabled = false;
bool previewOnly = true;
bool syncOnSeek = true;

Position lastPosition;
uint lastQueuedAt = 0;
bool hasQueued = false;
bool ended = false;
uintptr seekLibrary = 0;
uintptr seekProc = 0;
bool restoreEnabled = false;
uint playbackGeneration = 0;
bool restorePending = false;
uint restoreStartedAt = 0;
uint previousSampleAt = 0;
int seekTargetMs = 0;
uint seekPostedAt = 0;
bool preserveRemote = false;
bool seekSyncPending = false;
bool hasQueuedSeek = false;
uint lastSeekQueuedAt = 0;

Mutex pendingLock;
array<Position> pending;
bool workerRunning = false;
int workerId = 0;
uint replyGeneration = 0;
int remotePositionMs = -1;

// Only accessed by the network worker.
array<Media> catalog;
uint indexedAt = 0;
bool indexReady = false;
string token;
uint nonceCounter = 0;
bool buildingIndex = false;
bool indexIncomplete = false;
bool hadFailure = false;
uint failedAt = 0;

string GetTitle() { return "FnSync"; }
string GetVersion() { return "1.5"; }
string GetDesc() { return "Sync PotPlayer playback positions to a personal fnOS Media library."; }

void Log(const string &in message) {
    HostPrintUTF8("[FnSync] " + message + "\r\n");
}

string NormalizePath(const string &in input) {
    string path = input.MakeLower();
    path.replace("\\", "/");
    return path;
}

string ReadConfig() {
    string path = HostGetScriptFolder();
    if (!path.isEmpty() && path.Right(1) != "\\" && path.Right(1) != "/")
        path += "\\";
    uintptr file = HostFileOpen(path + CONFIG_NAME);
    if (file == 0) file = HostFileOpen(CONFIG_NAME);
    if (file == 0) return "";
    int64 size = HostFileLength(file);
    string data;
    if (size > 0 && size <= 65536) data = HostFileRead(file, int(size));
    HostFileClose(file);
    if (data.length() >= 3 && data[0] == 239 && data[1] == 187 && data[2] == 191)
        return data.substr(3);
    return data;
}

void LoadSeekExtension() {
    string folder = HostGetScriptFolder();
    folder.replace("/", "\\");
    while (folder.Right(1) == "\\") folder = folder.Left(folder.length() - 1);
    const string suffix = "\\playback\\statistics";
    if (folder.MakeLower().Right(suffix.length()) == suffix) {
        string path = folder.Left(folder.length() - suffix.length()) + "\\Lib\\FnSyncSeek.dll";
        seekLibrary = HostLoadLibrary(path);
        if (seekLibrary != 0) seekProc = HostGetProcAddress(seekLibrary, "FnSyncSeekMs");
    }
    if (seekProc == 0) {
        restoreEnabled = false;
        Log("Remote resume disabled: could not load Extension\\Lib\\FnSyncSeek.dll.");
    }
}

void OnInitialize() {
    JsonReader reader;
    JsonValue settings;
    if (!reader.parse(ReadConfig(), settings) || !settings.isObject()) {
        Log("Place a valid FnSync.json next to this extension.");
        return;
    }
    debugLog = settings["debug"].isBool() && settings["debug"].asBool();
    if (debugLog) HostOpenConsole();
    previewOnly = !settings["dry_run"].isBool() || settings["dry_run"].asBool();
    syncOnSeek = !settings["sync_on_seek"].isBool() || settings["sync_on_seek"].asBool();
    serverUrl = settings["server_url"].asString().TrimRight("/");
    username = settings["username"].asString();
    string password = settings["password"].asString();
    if (password.isEmpty()) {
        passwordHash = settings["password_sha256"].asString().MakeLower();
    } else {
        passwordHash = HostHashSHA256(password).MakeLower();
    }
    sourcePrefix = NormalizePath(settings["source_prefix"].asString());
    nasRoot = NormalizePath(settings["nas_root"].asString()).TrimRight("/");
    if (!nasRoot.isEmpty() && nasRoot.Left(1) != "/") {
        Log("nas_root must be an absolute NAS path.");
        return;
    }
    if (HostRegExpParse(serverUrl, "^(https://[A-Za-z0-9.-]+(?::[0-9]{1,5})?)$").isEmpty() ||
        username.isEmpty() || HostRegExpParse(passwordHash, "^([a-f0-9]{64})$").isEmpty() ||
        sourcePrefix.length() < 3 || sourcePrefix.Right(1) != "/") {
        Log("Set an HTTPS server URL, username, password and source_prefix in FnSync.json.");
        return;
    }
    restoreEnabled = !settings["restore_remote"].isBool() || settings["restore_remote"].asBool();
    if (restoreEnabled && !previewOnly) LoadSeekExtension();
    enabled = true;
    Log(previewOnly ? "Ready (preview only)." : "Ready.");
}

void OnFinalize() {
    if (enabled && !ended) QueueLast(seekSyncPending);
    if (workerId > 0) HostWaitThread(workerId, 80);
    if (seekLibrary != 0) HostFreeLibrary(seekLibrary);
}

string Quote(const string &in input) {
    const string hex = "0123456789abcdef";
    string quoted = "\"";
    for (uint i = 0; i < input.length(); i++) {
        uint8 value = input[i];
        if (value == 34) quoted += "\\\"";
        else if (value == 92) quoted += "\\\\";
        else if (value < 32) quoted += "\\u00" + hex.substr(value / 16, 1) + hex.substr(value % 16, 1);
        else quoted += input.substr(i, 1);
    }
    return quoted + "\"";
}

bool IsLeapYear(uint year) {
    return year % 4 == 0 && (year % 100 != 0 || year % 400 == 0);
}

int64 EpochSeconds() {
    datetime now;
    uint year = now.get_year();
    uint month = now.get_month();
    const array<uint> monthDays = {31, 28, 31, 30, 31, 30, 31, 31, 30, 31, 30, 31};
    int64 days = 0;
    for (uint y = 1970; y < year; y++) days += IsLeapYear(y) ? 366 : 365;
    for (uint m = 1; m < month; m++) {
        days += monthDays[m - 1];
        if (m == 2 && IsLeapYear(year)) days++;
    }
    days += now.get_day() - 1;
    return days * 86400 + int64(now.get_hour()) * 3600 + now.get_minute() * 60 + now.get_second();
}

bool ApiCall(const string &in endpoint, const string &in body, JsonValue &out data) {
    string timestamp = formatInt(EpochSeconds() * 1000);
    string nonce = formatUInt(100000 + ((HostGetTickCount() + nonceCounter++) % 900000));
    string material = AUTH_PREFIX + "_" + endpoint + "_" + nonce + "_" + timestamp;
    material += "_" + HostHashMD5(body).MakeLower() + "_" + MEDIA_CLIENT_ID;
    string sign = HostHashMD5(material).MakeLower();
    string header = "Accept: application/json\r\nContent-Type: application/json\r\n";
    header += "Authx: nonce=" + nonce + "&timestamp=" + timestamp + "&sign=" + sign + "\r\n";
    if (!token.isEmpty()) header += "Authorization: " + token + "\r\n";
    HostIncTimeOut(8000);
    uintptr http = HostOpenHTTP(serverUrl + endpoint, "Mozilla/5.0", header, body, true);
    if (http == 0) {
        Log("Connection failed: " + endpoint);
        if (buildingIndex) indexIncomplete = true;
        return false;
    }
    string text = HostGetContentHTTP(http);
    int status = HostGetStatusHTTP(http);
    HostCloseHTTP(http);
    JsonReader reader;
    JsonValue response;
    bool isJson = reader.parse(text, response) && response.isObject();
    JsonValue code = response["code"];
    if (status < 200 || status >= 300 || !isJson || !code.isInt() || code.asInt() != 0) {
        if (status == 401 || status == 403) token = "";
        string reason = isJson && code.isInt() ? "fnOS code " + formatInt(code.asInt()) : "no API response";
        if (code.isInt() && code.asInt() == 5000 && response["msg"].asString() == "invalid sign")
            reason += ", invalid sign";
        Log(endpoint + " (HTTP " + formatInt(status) + ", " + reason + ").");
        if (buildingIndex && (status != 400 && status != 404 || !isJson))
            indexIncomplete = true;
        return false;
    }
    data = response["data"];
    return true;
}

bool Login() {
    if (!token.isEmpty()) return true;
    JsonValue info;
    if (!ApiCall(API + "sys/config", "", info) || !info["initialized"].isBool()) {
        Log("Check the HTTPS address of your fnOS Media server.");
        return false;
    }
    string body = "{\"username\":" + Quote(username) + ",\"password\":" + Quote(passwordHash);
    body += ",\"app_name\":\"trimemedia-web\"}";
    JsonValue response;
    if (!ApiCall("/v/api/v2/user/loginByPassword", body, response)) return false;
    token = response["token"].asString();
    if (token.find("\r") >= 0 || token.find("\n") >= 0) token = "";
    if (token.isEmpty()) Log("Login did not return a token.");
    return !token.isEmpty();
}

JsonValue Rows(JsonValue data) {
    if (data.isArray()) return data;
    if (data.isObject() && data["list"].isArray()) return data["list"];
    if (data.isObject() && data["items"].isArray()) return data["items"];
    indexIncomplete = true;
    return JsonValue();
}

void IndexMedia(const string &in id) {
    JsonValue info;
    if (!ApiCall(API + "play/info", "{\"item_guid\":" + Quote(id) + "}", info)) return;
    string itemId = info["guid"].asString();
    if (itemId.isEmpty()) itemId = info["item"]["guid"].asString();
    string mediaId = info["media_guid"].asString();
    if (itemId != id || mediaId.isEmpty()) return;
    string body = "{\"media_guid\":" + Quote(mediaId);
    body += ",\"ip\":" + Quote(HostHashMD5(username).MakeLower());
    body += ",\"header\":{\"User-Agent\":[\"Mozilla/5.0\"]},\"level\":1}";
    JsonValue stream;
    if (!ApiCall(API + "stream", body, stream)) return;
    string path = NormalizePath(stream["file_stream"]["path"].asString());
    if (path.Left(1) != "/") return;
    Media entry;
    entry.path = path;
    entry.itemId = itemId;
    entry.mediaId = mediaId;
    catalog.insertLast(entry);
}

void IndexList(const string &in root, dictionary &inout visited, int depth) {
    dictionary listed;
    int count = 0;
    for (int page = 1; page <= 500; page++) {
        string body = "{\"ancestor_guid\":" + Quote(root);
        body += ",\"exclude_grouped_video\":1,\"sort_type\":\"DESC\",\"sort_column\":\"release_date\"";
        body += ",\"page_size\":100,\"page\":" + formatInt(page) + "}";
        JsonValue data;
        if (!ApiCall(API + "item/list", body, data)) return;
        JsonValue entries = Rows(data);
        int fresh = 0;
        for (int i = 0; i < entries.size(); i++) {
            JsonValue entry = entries[i];
            string id = entry["guid"].asString();
            if (id.isEmpty() || listed.exists(id)) continue;
            listed.set(id, true);
            fresh++;
            IndexEntry(entry, visited, depth + 1);
        }
        count += fresh;
        if (fresh == 0 || (data.isObject() && data["total"].isInt() && count >= data["total"].asInt()))
            return;
    }
    indexIncomplete = true;
}

void IndexEntry(JsonValue entry, dictionary &inout visited, int depth) {
    if (depth > 24) {
        indexIncomplete = true;
        return;
    }
    string id = entry["guid"].asString();
    if (id.isEmpty() || visited.exists(id)) return;
    visited.set(id, true);
    string type = entry["type"].asString();
    if (type == "Movie" || type == "Video" || type == "Episode") {
        if (!entry["can_play"].isInt() || entry["can_play"].asInt() != 0) IndexMedia(id);
    } else if (type == "TV" || type == "Season") {
        string endpoint = type == "TV" ? "season/list/" : "episode/list/";
        JsonValue data;
        if (!ApiCall(API + endpoint + id, "", data)) return;
        JsonValue entries = Rows(data);
        for (int i = 0; i < entries.size(); i++) IndexEntry(entries[i], visited, depth + 1);
    } else if (type == "Directory" || type == "MediaDB") {
        IndexList(id, visited, depth);
    }
}

bool BuildIndex() {
    JsonValue data;
    if (!Login() || !ApiCall(API + "mediadb/list", "", data)) return false;
    Log("Indexing the fnOS media library.");
    catalog.resize(0);
    indexIncomplete = false;
    buildingIndex = true;
    JsonValue libraries = Rows(data);
    dictionary visited;
    for (int i = 0; i < libraries.size(); i++) {
        string id = libraries[i]["guid"].asString();
        if (!id.isEmpty() && !visited.exists(id)) {
            visited.set(id, true);
            IndexList(id, visited, 0);
        }
    }
    buildingIndex = false;
    indexedAt = HostGetTickCount();
    indexReady = !indexIncomplete;
    Log("Indexed " + formatUInt(catalog.length()) + (indexReady ? " files." : " files (incomplete)."));
    return indexReady;
}

bool Match(const string &in relative, Media &out result) {
    if (nasRoot.isEmpty() && relative.find("/") < 0) return false;
    string suffix = "/" + relative;
    bool found = false;
    for (uint i = 0; i < catalog.length(); i++) {
        Media entry = catalog[i];
        bool same = nasRoot.isEmpty()
            ? entry.path.length() >= suffix.length() && entry.path.Right(suffix.length()) == suffix
            : entry.path == nasRoot + suffix;
        if (!same) continue;
        if (found && (entry.itemId != result.itemId || entry.mediaId != result.mediaId)) return false;
        result = entry;
        found = true;
    }
    return found;
}

bool EnsureIndex() {
    return (indexReady && uint(HostGetTickCount() - indexedAt) < INDEX_LIFETIME_MS) || BuildIndex();
}

int ReadRemotePosition(const Position &in progress) {
    if (!EnsureIndex() || !Login()) return -1;
    Media entry;
    if (!Match(progress.relativePath, entry)) {
        Log("No unique match: " + progress.relativePath);
        return -1;
    }
    JsonValue info;
    if (!ApiCall(API + "play/info", "{\"item_guid\":" + Quote(entry.itemId) + "}", info)) return -1;
    JsonValue item = info["item"];
    string id = info["guid"].asString();
    if (id.isEmpty()) id = item["guid"].asString();
    if (id != entry.itemId || info["media_guid"].asString() != entry.mediaId) {
        Log("Remote resume skipped because the selected media version differs.");
        return -1;
    }
    if (!info["ts"].isInt()) return -1;
    int seconds = info["ts"].asInt();
    if (seconds < 3 || seconds >= progress.durationMs / 1000 - 2) return 0;
    return seconds * 1000;
}

bool Upload(const Position &in progress) {
    if (!EnsureIndex()) return false;
    Media entry;
    if (!Match(progress.relativePath, entry)) {
        Log("No unique match: " + progress.relativePath);
        return true;
    }
    int position = (progress.positionMs + 500) / 1000;
    int duration = (progress.durationMs + 500) / 1000;
    if (position > duration) position = duration;
    if ((!progress.userSeek && position < 1) || duration < 1) return true;
    if (previewOnly) {
        Log("Preview match: " + progress.relativePath + " " + formatInt(position) + "/" + formatInt(duration) + "s");
        return true;
    }
    if (!Login()) return false;
    string body = "{\"item_guid\":" + Quote(entry.itemId) + ",\"media_guid\":" + Quote(entry.mediaId);
    body += ",\"resolution\":\"原画\",\"bitrate\":0,\"ts\":" + formatInt(position);
    body += ",\"duration\":" + formatInt(duration) + "}";
    JsonValue data;
    if (ApiCall(API + "play/record", body, data) && !(data.isBool() && !data.asBool())) {
        Log("Synced: " + progress.relativePath + " " + formatInt(position) + "/" + formatInt(duration) + "s");
        return true;
    }
    return false;
}

void Worker(any@ argument) {
    while (true) {
        Position progress;
        {
            LockGuard lock(pendingLock);
            if (pending.length() == 0) {
                workerRunning = false;
                return;
            }
            progress = pending[0];
            pending.removeAt(0);
        }
        bool coolingDown = hadFailure && uint(HostGetTickCount() - failedAt) < RETRY_DELAY_MS;
        bool success = false;
        if (progress.restore) {
            int target = coolingDown ? -1 : ReadRemotePosition(progress);
            success = target >= 0;
            {
                LockGuard lock(pendingLock);
                replyGeneration = progress.generation;
                remotePositionMs = target;
            }
        } else if (!coolingDown) {
            success = Upload(progress);
        }
        if (coolingDown) continue;
        hadFailure = !success;
        if (hadFailure) {
            failedAt = HostGetTickCount();
            Log("Sync paused for 60 seconds after the error.");
        }
    }
}

bool Queue(const Position &in request) {
    bool startWorker = false;
    {
        LockGuard lock(pendingLock);
        bool replaced = false;
        for (uint i = 0; i < pending.length(); i++) {
            if (pending[i].relativePath == request.relativePath && pending[i].restore == request.restore) {
                pending[i] = request;
                replaced = true;
                break;
            }
        }
        if (!replaced) {
            if (pending.length() >= 32) pending.removeAt(0);
            pending.insertLast(request);
        }
        if (!workerRunning) {
            workerRunning = true;
            startWorker = true;
        }
    }
    if (startWorker) {
        workerId = HostCreateThread(Worker, 0);
        if (workerId <= 0) {
            LockGuard lock(pendingLock);
            workerRunning = false;
            Log("Could not start the PotPlayer extension thread.");
            return false;
        }
    }
    return true;
}

void QueueLast(bool userSeek = false) {
    if (!enabled || restorePending || seekTargetMs > 0 || preserveRemote ||
        lastPosition.relativePath.isEmpty() || (!userSeek && lastPosition.positionMs < 1000)) return;
    Position progress = lastPosition;
    progress.userSeek = userSeek;
    if (!Queue(progress)) return;
    lastQueuedAt = HostGetTickCount();
    hasQueued = true;
    if (userSeek) {
        seekSyncPending = false;
        hasQueuedSeek = true;
        lastSeekQueuedAt = lastQueuedAt;
        if (debugLog) Log("Seek queued: " + progress.relativePath + " " + formatInt(progress.positionMs / 1000) + "s");
    }
}

string RelativePath(const string &in source) {
    string path = NormalizePath(source);
    if (!enabled || path.length() <= sourcePrefix.length() ||
        path.Left(sourcePrefix.length()) != sourcePrefix)
        return "";
    return path.substr(sourcePrefix.length());
}

void BeginPlayback() {
    playbackGeneration++;
    restorePending = false;
    seekTargetMs = 0;
    preserveRemote = false;
    hasQueued = false;
    ended = false;
    previousSampleAt = 0;
    seekSyncPending = false;
    hasQueuedSeek = false;
}

void BeginRestore(uint now) {
    if (!restoreEnabled) return;
    restoreStartedAt = now;
    restorePending = Queue(Position(lastPosition.relativePath, lastPosition.positionMs,
                                    lastPosition.durationMs, true, playbackGeneration));
    if (!restorePending) preserveRemote = !previewOnly;
}

bool IsPlaybackJump(int previousMs, int currentMs, uint elapsedMs) {
    int64 delta = int64(currentMs) - previousMs;
    // Allow up to 4x playback and normal jitter at callback boundaries.
    return delta <= -2000 || delta > int64(elapsedMs) * 4 + 2000;
}

void UpdateRestore(uint now, bool localJump) {
    if (seekTargetMs > 0) {
        int delta = lastPosition.positionMs - seekTargetMs;
        uint elapsed = now - seekPostedAt;
        if (delta >= -3500 && delta <= int(elapsed * 2) + 3500) {
            Log("Restored: " + lastPosition.relativePath + " " + formatInt(seekTargetMs / 1000) + "s");
            seekTargetMs = 0;
        } else if (elapsed >= 7000) {
            seekTargetMs = 0;
            preserveRemote = true;
            Log("Remote resume seek was not confirmed. Preserving the remote record for this playback.");
        }
        return;
    }
    if (!restorePending) return;
    if (localJump) {
        restorePending = false;
        Log("Remote resume skipped after a local seek.");
        return;
    }
    int remote = -1;
    bool received = false;
    {
        LockGuard lock(pendingLock);
        if (replyGeneration == playbackGeneration) {
            remote = remotePositionMs;
            received = true;
        }
    }
    if (!received && uint(now - restoreStartedAt) < 60000) return;
    restorePending = false;
    if (remote < 0) {
        preserveRemote = !previewOnly;
        Log("Remote resume unavailable. Existing remote progress is preserved.");
        return;
    }
    if (remote == 0) return;
    if (previewOnly) {
        Log("Preview remote resume: " + lastPosition.relativePath + " " + formatInt(remote / 1000) + "s");
        return;
    }
    int distance = lastPosition.positionMs - remote;
    if (distance >= -1500 && distance <= 1500) return;
    if (HostCallProcInt(seekProc, "I", remote) == 0) {
        preserveRemote = true;
        Log("Could not seek to the remote position. Existing remote progress is preserved.");
        return;
    }
    seekTargetMs = remote;
    seekPostedAt = now;
}

void PlaybackTime(const string &in path, int firstMs, int secondMs) {
    string relative = RelativePath(path);
    if (relative.isEmpty() || firstMs < 0 || secondMs < 0) return;
    // Some builds report duration first. Playback position is at most duration.
    int duration = firstMs >= secondMs ? firstMs : secondMs;
    int position = firstMs >= secondMs ? secondMs : firstMs;
    if (duration <= 0) return;
    bool continuing = lastPosition.relativePath == relative;
    int previous = lastPosition.positionMs;
    if (!continuing) {
        if (!ended) QueueLast(seekSyncPending);
        BeginPlayback();
    }
    if (ended && position > duration / 2) return;
    ended = false;
    lastPosition = Position(relative, position, duration);
    uint now = HostGetTickCount();
    if (!continuing) BeginRestore(now);
    bool localJump = continuing && previousSampleAt != 0 && seekTargetMs == 0 &&
        IsPlaybackJump(previous, position, now - previousSampleAt);
    UpdateRestore(now, localJump);
    previousSampleAt = now;
    if (localJump && syncOnSeek) {
        seekSyncPending = true;
        preserveRemote = false;
    }
    if (seekSyncPending) {
        if (!hasQueuedSeek || uint(now - lastSeekQueuedAt) >= SEEK_BATCH_MS) QueueLast(true);
    } else if (!hasQueued || uint(now - lastQueuedAt) >= SYNC_INTERVAL_MS) {
        QueueLast();
    }
}

void PlaybackPause(const string &in path) {
    if (!ended && RelativePath(path) == lastPosition.relativePath) QueueLast(seekSyncPending);
}

void PlaybackComplete(const string &in path) {
    if (lastPosition.relativePath.isEmpty() || RelativePath(path) != lastPosition.relativePath) return;
    lastPosition.positionMs = lastPosition.durationMs;
    QueueLast();
    ended = true;
}

void PlaybackClose(const string &in path) {
    if (lastPosition.relativePath.isEmpty() || RelativePath(path) != lastPosition.relativePath) return;
    if (!ended) QueueLast(seekSyncPending);
    lastPosition = Position();
    BeginPlayback();
}
