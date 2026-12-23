#include "win_translation.h"
#include "dialog.h"
#include <wincred.h>
#include <winhttp.h>
#include <stdlib.h>
#include <wchar.h>

#define TARGET L"SnipLite/Translation/v1"
#define LIMIT (1024 * 1024)
extern size_t snip_google_payload(const char *, char *, size_t);
extern size_t snip_google_reply(const char *, size_t, char *, size_t);
extern size_t snip_chat_payload(const char *, const char *, char *, size_t);
extern size_t snip_chat_reply(const char *, size_t, char *, size_t);

typedef struct {
    wchar_t host[256], path[512], key[1025];
    INTERNET_PORT port;
    bool secure;
    char model[512];
} api_t;

struct translation {
    LONG refs, done;
    api_t api;
    bool google;
    DWORD status;
    wchar_t *result;
    char input[];
};

static bool endpoint(api_t *api, const wchar_t *url) {
    if (!url || !*url || wcslen(url) > 255 || wcspbrk(url, L"?#@\\ \t\r\n")) return false;
    URL_COMPONENTS u = { .dwStructSize = sizeof(u), .lpszHostName = api->host,
        .dwHostNameLength = ARRAYSIZE(api->host), .lpszUrlPath = api->path,
        .dwUrlPathLength = ARRAYSIZE(api->path) };
    if (!WinHttpCrackUrl(url, 0, 0, &u) || !*api->host) return false;
    api->secure = u.nScheme == INTERNET_SCHEME_HTTPS;
    if (!api->secure && (u.nScheme != INTERNET_SCHEME_HTTP ||
        (wcscmp(api->host, L"127.0.0.1") && _wcsicmp(api->host, L"localhost")))) return false;
    api->port = u.nPort;
    size_t n = wcslen(api->path);
    while (n && api->path[n - 1] == '/') api->path[--n] = 0;
    const wchar_t suffix[] = L"/chat/completions";
    size_t m = ARRAYSIZE(suffix) - 1;
    if (!n) wcscpy(api->path, L"/v1/chat/completions");
    else if (n < m || wcscmp(api->path + n - m, suffix)) wcscat(api->path, suffix);
    return true;
}

static bool valid_key(const wchar_t *key) {
    for (; *key; ++key) if (*key < 33 || *key > 126) return false;
    return true;
}

#define MODEL_REG L"Software\\SnipLite\\Translation"
#define MODEL_COUNT 8

/* The original single-model credential stays in slot zero. No keys in the registry. */
static const wchar_t *targets[MODEL_COUNT] = {
    TARGET, TARGET L"/1", TARGET L"/2", TARGET L"/3",
    TARGET L"/4", TARGET L"/5", TARGET L"/6", TARGET L"/7"
};
static const struct { const wchar_t *url, *model; } presets[] = {
    { L"", L"" },
    { L"https://api.openai.com/v1", L"gpt-4.1-mini" },
    { L"https://api.deepseek.com/v1", L"deepseek-v4-flash" },
    { L"https://api.moonshot.cn/v1", L"kimi-k2.5" },
    { L"", L"" }
};

static DWORD active_slot(void) {
    DWORD slot = 0, len = sizeof(slot);
    LSTATUS status = RegGetValueW(HKEY_CURRENT_USER, MODEL_REG, L"Active",
        RRF_RT_REG_DWORD, NULL, &slot, &len);
    if (status == ERROR_FILE_NOT_FOUND || status == ERROR_PATH_NOT_FOUND) return 0;
    return status == ERROR_SUCCESS ? slot : MODEL_COUNT;
}

static bool activate(DWORD slot) {
    return RegSetKeyValueW(HKEY_CURRENT_USER, MODEL_REG, L"Active", REG_DWORD,
                           &slot, sizeof(slot)) == ERROR_SUCCESS;
}

void translation_refresh(void) {
    DWORD active = active_slot();
    for (DWORD i = 0; i < MODEL_COUNT; ++i) {
        PCREDENTIALW c = NULL;
        char label[512] = {0};
        if (CredReadW(targets[i], CRED_TYPE_GENERIC, 0, &c)) {
            wchar_t title[416];
            api_t api = {0};
            endpoint(&api, c->Comment);
            swprintf(title, ARRAYSIZE(title), L"%ls%ls  ·  %.80ls", i == active ? L"✓  " : L"",
                     c->UserName ? c->UserName : L"", api.host);
            if (!win_utf8(title, label, sizeof(label))) strcpy(label, "Model");
            CredFree(c);
        } else if (GetLastError() != ERROR_NOT_FOUND) {
            strcpy(label, "Unavailable");
        }
        snip_core_model_label(i, label);
    }
}

bool translation_delete(HWND h) {
    DWORD slot = snip_core_model_slot();
    if (slot >= MODEL_COUNT || MessageBoxW(h, translation_zh() ?
        L"删除此模型和它的密钥？删除正在使用的模型后，需手动启用其他模型。" :
        L"Delete this model and its key? No other model will be activated automatically.",
        L"SnipLite", MB_YESNO | MB_DEFBUTTON2 | MB_ICONWARNING) != IDYES) return false;
    if ((slot == active_slot() && !activate(MODEL_COUNT)) ||
        !CredDeleteW(targets[slot], CRED_TYPE_GENERIC, 0)) {
        win_notice(translation_zh() ? L"删除失败" : L"Delete failed", 1800);
        return false;
    }
    translation_refresh();
    return true;
}

static bool load_api(api_t *api) {
    PCREDENTIALW c = NULL;
    DWORD slot = active_slot();
    if (slot >= MODEL_COUNT || !CredReadW(targets[slot], CRED_TYPE_GENERIC, 0, &c)) return false;
    bool ok = c->UserName && *c->UserName && endpoint(api, c->Comment) &&
        win_utf8(c->UserName, api->model, sizeof(api->model)) &&
        c->CredentialBlobSize < sizeof(api->key) && !(c->CredentialBlobSize % sizeof(wchar_t));
    if (ok && c->CredentialBlobSize) memcpy(api->key, c->CredentialBlob, c->CredentialBlobSize);
    CredFree(c);
    return ok && valid_key(api->key);
}

void translation_load_fields(HWND h) {
    SendDlgItemMessageW(h, IDC_ENDPOINT, EM_SETLIMITTEXT, 255, 0);
    SendDlgItemMessageW(h, IDC_MODEL, EM_SETLIMITTEXT, 120, 0);
    SendDlgItemMessageW(h, IDC_TOKEN, EM_SETLIMITTEXT, 1024, 0);
    PCREDENTIALW c = NULL;
    DWORD slot = snip_core_model_slot(), provider = snip_core_model_provider();
    if (slot >= MODEL_COUNT || provider >= ARRAYSIZE(presets)) return;
    if (provider) {
        SetDlgItemTextW(h, IDC_ENDPOINT, presets[provider].url);
        SetDlgItemTextW(h, IDC_MODEL, presets[provider].model);
        return;
    }
    if (CredReadW(targets[slot], CRED_TYPE_GENERIC, 0, &c)) {
        SetDlgItemTextW(h, IDC_ENDPOINT, c->Comment);
        SetDlgItemTextW(h, IDC_MODEL, c->UserName);
        CredFree(c);
    }
}

bool translation_save_fields(HWND h) {
    bool zh = translation_zh();
    DWORD slot = snip_core_model_slot();
    if (slot >= MODEL_COUNT) return false;
    wchar_t url[256], model[121], key[1025];
    GetDlgItemTextW(h, IDC_ENDPOINT, url, ARRAYSIZE(url));
    GetDlgItemTextW(h, IDC_MODEL, model, ARRAYSIZE(model));
    GetDlgItemTextW(h, IDC_TOKEN, key, ARRAYSIZE(key));
    api_t api = {0};
    bool valid = endpoint(&api, url) && *model && valid_key(key);
    PCREDENTIALW old = NULL;
    CREDENTIALW c = { .Type = CRED_TYPE_GENERIC, .TargetName = (LPWSTR)targets[slot], .Comment = url,
        .UserName = model, .Persist = CRED_PERSIST_LOCAL_MACHINE, .CredentialBlob = (BYTE *)key,
        .CredentialBlobSize = (DWORD)(wcslen(key) * sizeof(wchar_t)) };
    bool exists = CredReadW(targets[slot], CRED_TYPE_GENERIC, 0, &old);
    if (!exists && GetLastError() != ERROR_NOT_FOUND) valid = false;
    if (snip_core_model_provider() && exists) valid = false;
    if (!*key && exists && old->Comment && !wcscmp(old->Comment, url)) {
        c.CredentialBlob = old->CredentialBlob;
        c.CredentialBlobSize = old->CredentialBlobSize;
    }
    bool saved = valid && CredWriteW(&c, 0);
    SecureZeroMemory(key, sizeof(key));
    if (old) CredFree(old);
    if (saved) {
        SetDlgItemTextW(h, IDC_TOKEN, L"");
        bool enabled = activate(slot);
        translation_refresh();
        if (!enabled) win_notice(zh ? L"已保存，启用失败" : L"Saved, activation failed", 1800);
        return enabled;
    }
    MessageBoxW(h, zh ? L"保存失败，请检查 HTTPS 地址、模型名称和 Key。仅本机允许 HTTP。"
        : L"Cannot save. Check HTTPS URL, model and key. HTTP is limited to localhost.", L"SnipLite", MB_ICONWARNING);
    return false;
}

void translation_release(translation_t *j) {
    if (!j || InterlockedDecrement(&j->refs)) return;
    free(j->result);
    SecureZeroMemory(&j->api, sizeof(j->api));
    free(j);
}

static DWORD WINAPI translate_worker(void *arg) {
    translation_t *j = arg;
    api_t *a = &j->api;
    char *body = malloc(LIMIT), *reply = malloc(LIMIT + 1);
    HINTERNET session = NULL, conn = NULL, req = NULL;
    wchar_t headers[1152] = L"Content-Type: application/json; charset=utf-8\r\n";
    if (!body || !reply) goto end;
    size_t size;
    if (j->google) {
        wcscpy(headers, L"Content-Type: application/x-www-form-urlencoded; charset=utf-8\r\n");
        size = snip_google_payload(j->input, body, LIMIT);
    } else {
        size = snip_chat_payload(a->model, j->input, body, LIMIT);
    }
    if (!size) goto end;
    if (!j->google && *a->key) {
        wcscat(headers, L"Authorization: Bearer ");
        wcscat(headers, a->key);
        wcscat(headers, L"\r\n");
    }
    session = WinHttpOpen(L"SnipLite", a->secure ? WINHTTP_ACCESS_TYPE_AUTOMATIC_PROXY : WINHTTP_ACCESS_TYPE_NO_PROXY,
                          NULL, NULL, 0);
    if (!session || !WinHttpSetTimeouts(session, 5000, 8000, 15000, j->google ? 15000 : 60000)) goto end;
    conn = WinHttpConnect(session, a->host, a->port, 0);
    if (!conn) goto end;
    req = WinHttpOpenRequest(conn, L"POST", a->path, NULL, NULL, NULL, a->secure ? WINHTTP_FLAG_SECURE : 0);
    DWORD policy = WINHTTP_OPTION_REDIRECT_POLICY_NEVER, n = sizeof(j->status);
    if (!req || !WinHttpSetOption(req, WINHTTP_OPTION_REDIRECT_POLICY, &policy, sizeof(policy)) ||
        !WinHttpSendRequest(req, headers, (DWORD)-1, body, (DWORD)size, (DWORD)size, 0) ||
        !WinHttpReceiveResponse(req, NULL) ||
        !WinHttpQueryHeaders(req, WINHTTP_QUERY_STATUS_CODE | WINHTTP_QUERY_FLAG_NUMBER, NULL, &j->status, &n, NULL) ||
        j->status != 200) goto end;
    DWORD total = 0, read = 0;
    do {
        if (!WinHttpReadData(req, reply + total, LIMIT + 1 - total, &read)) goto end;
        total += read;
        if (total > LIMIT) goto end;
    } while (read);
    size = j->google ? snip_google_reply(reply, total, body, LIMIT - 1) :
                       snip_chat_reply(reply, total, body, LIMIT - 1);
    if (size) {
        body[size] = 0;
        j->result = calloc(size + 1, sizeof(wchar_t));
        if (j->result && !win_wide(body, j->result, (int)size + 1)) { free(j->result); j->result = NULL; }
    }
end:
    if (req) WinHttpCloseHandle(req);
    if (conn) WinHttpCloseHandle(conn);
    if (session) WinHttpCloseHandle(session);
    SecureZeroMemory(headers, sizeof(headers));
    SecureZeroMemory(a, sizeof(*a));
    free(body);
    free(reply);
    InterlockedExchange(&j->done, 1);
    translation_release(j);
    return 0;
}

/* A Chinese passage targets English. Kana and Hangul disambiguate mixed text. */
static bool google_targets_english(const wchar_t *text) {
    bool han = false;
    for (; *text; ++text) {
        wchar_t c = *text;
        if ((c >= 0x3040 && c <= 0x30ff) || (c >= 0xac00 && c <= 0xd7af)) return false;
        if ((c >= 0x3400 && c <= 0x4dbf) || (c >= 0x4e00 && c <= 0x9fff)) han = true;
    }
    return han;
}

translation_t *translation_start(HWND edit, bool google) {
    DWORD start = 0, end = 0;
    bool zh = translation_zh();
    SendMessageW(edit, EM_GETSEL, (WPARAM)&start, (LPARAM)&end);
    int n = GetWindowTextLengthW(edit);
    if (n <= 0 || start > end || end > (DWORD)n) return NULL;
    if (start == end) {
        start = 0;
        end = (DWORD)n;
    }
    if (end - start > (google ? 5000u : 32000u)) {
        win_notice(zh ? L"请选择较短的文字" : L"Select a shorter passage", 1800);
        return NULL;
    }
    wchar_t *text = malloc(((size_t)n + 1) * sizeof(*text));
    size_t cap = 3 * (end - start) + 1;
    translation_t *j = calloc(1, sizeof(*j) + cap);
    bool ok = j && text && GetWindowTextW(edit, text, n + 1) == n;
    if (ok) {
        text[end] = 0;
        j->google = google;
        if (google) {
            j->api.secure = true;
            j->api.port = INTERNET_DEFAULT_HTTPS_PORT;
            wcscpy(j->api.host, L"translate.googleapis.com");
            wcscpy(j->api.path, L"/translate_a/single?client=gtx&sl=auto&dt=t&dj=1&tl=");
            wcscat(j->api.path, google_targets_english(text + start) ? L"en" : L"zh-CN");
        }
        ok = win_utf8(text + start, j->input, (int)cap) > 1;
    }
    free(text);
    if (!ok) { free(j); MessageBeep(MB_ICONWARNING); return NULL; }
    j->refs = 1;
    if (!google && !load_api(&j->api)) {
        translation_release(j);
        win_notice(zh ? L"请先在首选项 → 模型配置中启用模型" : L"Enable a model in Preferences > Model setup", 2400);
        return NULL;
    }
    InterlockedIncrement(&j->refs);
    HANDLE thread = CreateThread(NULL, 0, translate_worker, j, 0, NULL);
    if (!thread) {
        translation_release(j);
        translation_release(j);
        MessageBeep(MB_ICONWARNING);
        return NULL;
    }
    CloseHandle(thread);
    return j;
}

bool translation_ready(translation_t *j, HWND result, HWND copy_button) {
    if (!InterlockedCompareExchange(&j->done, 0, 0)) return false;
    bool zh = translation_zh();
    const wchar_t *message = j->result;
    if (!message) {
        if (j->google) {
            message = j->status == 429 ?
                (zh ? L"Google 翻译请求过于频繁，请稍后再试。" : L"Google Translate rate limit. Try again later.") :
                (zh ? L"Google 翻译暂不可用，请检查网络或稍后重试。" : L"Google Translate unavailable. Check your connection.");
        } else switch (j->status) {
            case 401: case 403: message = zh ? L"认证失败，请检查 API Key 和模型权限。" : L"Check API key and permissions."; break;
            case 429: message = zh ? L"请求受限，请检查额度或稍后重试。" : L"Rate limited. Check quota or retry later."; break;
            case 200: message = zh ? L"未收到有效译文，请检查接口兼容性。" : L"Invalid chat completion response."; break;
            default: message = zh ? L"翻译失败，请检查网络、API 地址及模型名称。" : L"Check network, API URL and model."; break;
        }
    }
    SetWindowTextW(result, message);
    if (j->result) ShowWindow(copy_button, SW_SHOWNA);
    return true;
}
