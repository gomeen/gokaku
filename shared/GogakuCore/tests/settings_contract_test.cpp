// 设置契约向量：两端共跑的同一组输入与期望结论。
// 这里冻结的是「读侧规范化」的行为，不依赖词典数据、平台路径或会话。
#include "gogaku_core.h"

#include "json.hpp"

#include <cstdio>
#include <cstring>
#include <string>
#include <vector>

namespace {

using Json = nlohmann::json;

int failures = 0;

void check(bool condition, const char *name, const std::string &detail) {
    if (condition) return;
    std::fprintf(stderr, "FAIL %s: %s\n", name, detail.c_str());
    ++failures;
}

struct Result {
    int32_t code = -1;
    int32_t migrated = 0;
    std::string text;
    Json value;
};

Result normalize(const std::string &raw) {
    Result result;
    char *buffer = nullptr;
    size_t size = 0;
    result.code = gc_settings_normalize(raw.data(), raw.size(), &buffer, &size, &result.migrated);
    if (result.code == 0 && buffer) {
        result.text.assign(buffer, size);
        result.value = Json::parse(buffer, buffer + size, nullptr, false);
    }
    gc_contract_free(buffer);
    return result;
}

struct Case {
    const char *name;
    const char *input;
    Json expect;                     // 逐键深比较
    std::vector<std::string> absent; // 规范结果里必须不存在
    int32_t migrated;
};

void runCase(const Case &test) {
    Result result = normalize(test.input);
    check(result.code == 0, test.name, "返回码 " + std::to_string(result.code));
    if (result.code != 0) return;
    check(result.text.size() == std::strlen(result.text.c_str()), test.name,
          "输出没有按 out_len 以 NUL 结尾");
    check(!result.value.is_discarded() && result.value.is_object(), test.name,
          "输出不是 JSON 对象");
    check(result.migrated == test.migrated, test.name,
          "migrated=" + std::to_string(result.migrated) + " 期望 " +
              std::to_string(test.migrated));
    for (auto entry = test.expect.begin(); entry != test.expect.end(); ++entry) {
        auto found = result.value.find(entry.key());
        check(found != result.value.end() && *found == entry.value(), test.name,
              "字段 " + entry.key() + " = " +
                  (found == result.value.end() ? std::string("<缺失>") : found->dump()) +
                  " 期望 " + entry.value().dump());
    }
    for (const std::string &key : test.absent) {
        check(result.value.find(key) == result.value.end(), test.name,
              "字段 " + key + " 应已删除");
    }
}

}  // namespace

int main() {
    // 空输入与默认值：缺字段全部回落到默认，两个平台看到同一份对象。
    {
        Result result = normalize("{}");
        check(result.code == 0, "empty-object", "返回码 " + std::to_string(result.code));
        check(result.migrated == 0, "empty-object", "空对象不应算迁移");
        Json expected{{"schemaVersion", 2},
                      {"recording", true},
                      {"excludedApplications", Json::array()},
                      {"ignoredWords", Json::array()},
                      {"applications", Json::object()},
                      {"modeShortcut", Json{{"key", "k"}, {"modifiers", 393216}}},
                      {"directionShortcut", Json{{"key", "j"}, {"modifiers", 393216}}},
                      {"candidateTheme", "rime-macos-like"},
                      {"userCandidateThemes", Json::array()},
                      {"builtinThemeOverrides", Json::object()},
                      {"inputScheme", "xiaohe"},
                      {"fuzzyPinyin", Json::array()},
                      {"candidateFontSize", 14},
                      {"candidateLayout", "vertical"},
                      {"candidateRenderer", "bitmap"},
                      {"horizontalPageSize", 7},
                      {"verticalPageSize", 9},
                      {"glossEnabled", true},
                      {"inputLettersEnabled", true},
                      {"fullPinyinPreedit", true},
                      {"frequencyEnabled", true},
                      {"englishCandidatesEnabled", true},
                      {"learningTranslationEnabled", false},
                      {"preferredMode", "normal"},
                      {"preferredDirection", "zhToEn"},
                      {"volcengineUsageMonth", ""},
                      {"volcengineUsageCharacters", 0},
                      {"liteModeEnabled", false},
                      {"modeOnboardingCompleted", false}};
        for (auto entry = expected.begin(); entry != expected.end(); ++entry) {
            auto found = result.value.find(entry.key());
            check(found != result.value.end() && *found == entry.value(), "empty-object",
                  "默认字段 " + entry.key());
        }
        check(result.value.size() == expected.size(), "empty-object",
              "默认对象有多余字段：" + result.value.dump());
        // 缺键与空数组必须区分：缺键交给平台补出厂清单，空数组不复活。
        check(result.value.find("appDefaultEnglish") == result.value.end(), "empty-object",
              "缺 appDefaultEnglish 时不应输出空数组");
    }

    // NULL／空缓冲：按空对象处理，不崩。
    {
        char *buffer = nullptr;
        size_t size = 0;
        int32_t migrated = -1;
        int32_t code = gc_settings_normalize(nullptr, 0, &buffer, &size, &migrated);
        check(code == 0, "null-input", "返回码 " + std::to_string(code));
        check(buffer && size > 0 && migrated == 0, "null-input", "空缓冲应产出默认对象");
        gc_contract_free(buffer);
    }

    // 畸形输入：不是 JSON、不是对象，都明确拒绝而不是猜。
    for (const char *input : {"not json", "[1,2,3]", "\"text\"", "{\"a\":}"}) {
        Result result = normalize(input);
        check(result.code == 2, "malformed", std::string("输入 ") + input + " 返回码 " +
                                                     std::to_string(result.code));
    }
    {
        char *buffer = nullptr;
        size_t size = 0;
        check(gc_settings_normalize("{}", 2, &buffer, nullptr, nullptr) == 1, "bad-args",
              "out_len 为 NULL 应返回 1");
        check(gc_settings_normalize(nullptr, 5, &buffer, &size, nullptr) == 1, "bad-args",
              "raw 为 NULL 但长度非 0 应返回 1");
    }

    const std::vector<Case> cases = {
        {"schema1-quickmt",
         R"({"schemaVersion":1,"learningTranslationBackend":"quickmt","learningTranslationEnabled":true})",
         Json{{"schemaVersion", 2}, {"learningTranslationEnabled", false}},
         {"learningTranslationBackend"},
         1},
        {"schema1-small100",
         R"({"schemaVersion":1,"learningTranslationBackend":"small100"})",
         Json{{"learningTranslationEnabled", false}},
         {"learningTranslationBackend"},
         1},
        {"schema1-volcengine-default-on",
         R"({"schemaVersion":1,"learningTranslationBackend":"volcengine"})",
         Json{{"learningTranslationEnabled", true}},
         {"learningTranslationBackend"},
         1},
        {"schema1-volcengine-stored-off",
         R"({"schemaVersion":1,"learningTranslationBackend":"volcengine","learningTranslationEnabled":false})",
         Json{{"learningTranslationEnabled", false}},
         {"learningTranslationBackend"},
         1},
        {"schema1-missing-backend",
         R"({"schemaVersion":1,"learningTranslationEnabled":true})",
         Json{{"learningTranslationEnabled", false}},
         {"learningTranslationBackend"},
         1},
        {"no-schemaVersion-legacy-backend",
         R"({"learningTranslationBackend":"quickmt","learningTranslationEnabled":true})",
         Json{{"schemaVersion", 2}, {"learningTranslationEnabled", false}},
         {"learningTranslationBackend"},
         1},
        {"no-schemaVersion-plain-file-stays-quiet",
         R"({"candidateFontSize":13})",
         Json{{"schemaVersion", 2}, {"candidateFontSize", 13}},
         {},
         0},
        {"app-list-absent-key-omitted",
         R"({"candidateFontSize":14})",
         Json{{"candidateFontSize", 14}},
         {"appDefaultEnglish"},
         0},
        {"app-list-empty-stays-empty",
         R"({"appDefaultEnglish":[]})",
         Json{{"appDefaultEnglish", Json::array()}},
         {},
         0},
        {"shortcut-cleared-preserved",
         R"({"directionShortcut":{"key":"","modifiers":0,"disabled":true}})",
         Json{{"directionShortcut",
               Json{{"key", ""}, {"modifiers", 0}, {"disabled", true}}}},
         {},
         0},
        {"shortcut-empty-key-without-disabled-falls-back",
         R"({"modeShortcut":{"key":"","modifiers":0}})",
         Json{{"modeShortcut", Json{{"key", "k"}, {"modifiers", 393216}}}},
         {},
         0},
        {"shortcut-negative-modifiers-falls-back",
         R"({"modeShortcut":{"key":"k","modifiers":-1}})",
         Json{{"modeShortcut", Json{{"key", "k"}, {"modifiers", 393216}}}},
         {},
         0},
        {"huge-integer-clamps-instead-of-wrapping",
         R"({"candidateFontSize":9999999999999999999,"volcengineUsageCharacters":9999999999999999999})",
         Json{{"candidateFontSize", 16}, {"volcengineUsageCharacters", 2147483647}},
         {},
         0},
        {"schemaVersion-wrong-type-reads-as-legacy",
         R"({"schemaVersion":"2","learningTranslationBackend":"quickmt","learningTranslationEnabled":true})",
         Json{{"schemaVersion", 2}, {"learningTranslationEnabled", false}},
         {"learningTranslationBackend"},
         1},
        {"schema2-enabled",
         R"({"schemaVersion":2,"learningTranslationEnabled":true})",
         Json{{"schemaVersion", 2}, {"learningTranslationEnabled", true}},
         {"learningTranslationBackend"},
         0},
        {"schema2-legacy-key-dropped",
         R"({"schemaVersion":2,"learningTranslationBackend":"volcengine","learningTranslationEnabled":false})",
         Json{{"learningTranslationEnabled", false}},
         {"learningTranslationBackend"},
         0},
        {"future-schema-reads-known",
         R"({"schemaVersion":9,"candidateFontSize":15})",
         Json{{"schemaVersion", 2}, {"candidateFontSize", 15}},
         {},
         0},
        {"font-size-clamped-high",
         R"({"candidateFontSize":99})",
         Json{{"candidateFontSize", 16}},
         {},
         0},
        {"font-size-clamped-low",
         R"({"candidateFontSize":0})",
         Json{{"candidateFontSize", 12}},
         {},
         0},
        {"font-size-wrong-type",
         R"({"candidateFontSize":"big"})",
         Json{{"candidateFontSize", 14}},
         {},
         0},
        {"app-list-legacy-strings",
         R"({"appDefaultEnglish":["com.a","com.b"]})",
         Json{{"appDefaultEnglish",
               Json::array({Json{{"id", "com.a"}, {"enabled", true}},
                            Json{{"id", "com.b"}, {"enabled", true}}})}},
         {},
         0},
        {"app-list-mixed-and-duplicate",
         R"({"appDefaultEnglish":[{"id":"a","enabled":false},"a",{"id":"c"},{"enabled":true},7]})",
         Json{{"appDefaultEnglish",
               Json::array({Json{{"id", "a"}, {"enabled", false}},
                            Json{{"id", "c"}, {"enabled", true}}})}},
         {},
         0},
        {"string-arrays-deduped",
         R"({"fuzzyPinyin":["an","an","en",5],"excludedApplications":["x","x","y"]})",
         Json{{"fuzzyPinyin", Json::array({"an", "en"})},
              {"excludedApplications", Json::array({"x", "y"})}},
         {},
         0},
        {"shortcut-invalid-falls-back",
         R"({"modeShortcut":{"key":"","modifiers":5},"directionShortcut":{"key":"j","modifiers":"nope"}})",
         Json{{"modeShortcut", Json{{"key", "k"}, {"modifiers", 393216}}},
              {"directionShortcut", Json{{"key", "j"}, {"modifiers", 393216}}}},
         {},
         0},
        {"shortcut-disabled-preserved",
         R"({"modeShortcut":{"key":"k","modifiers":393216,"disabled":true}})",
         Json{{"modeShortcut",
               Json{{"key", "k"}, {"modifiers", 393216}, {"disabled", true}}}},
         {},
         0},
        {"input-scheme-enum",
         R"({"inputScheme":"doublePinyin"})",
         Json{{"inputScheme", "xiaohe"}},
         {},
         0},
        // 新增内置双拼方案：settings.json 里的 ID 原样保留（两端共跑）。
        {"input-scheme-zrm", R"({"inputScheme":"ziranma"})", Json{{"inputScheme", "ziranma"}}, {}, 0},
        {"input-scheme-mspy", R"({"inputScheme":"mspy"})", Json{{"inputScheme", "mspy"}}, {}, 0},
        {"input-scheme-abc", R"({"inputScheme":"abc"})", Json{{"inputScheme", "abc"}}, {}, 0},
        {"input-scheme-ziguang", R"({"inputScheme":"ziguang"})", Json{{"inputScheme", "ziguang"}}, {}, 0},
        {"input-scheme-pinyinjiajia",
         R"({"inputScheme":"pinyinjiajia"})",
         Json{{"inputScheme", "pinyinjiajia"}}, {}, 0},
        {"input-scheme-gb", R"({"inputScheme":"gb"})", Json{{"inputScheme", "gb"}}, {}, 0},
        {"preference-enums",
         R"({"preferredMode":"auto","preferredDirection":"enToZh"})",
         Json{{"preferredMode", "normal"}, {"preferredDirection", "enToZh"}},
         {},
         0},
        {"usage-month-shape",
         R"({"volcengineUsageMonth":"2026-11","volcengineUsageCharacters":42})",
         Json{{"volcengineUsageMonth", "2026-11"}, {"volcengineUsageCharacters", 42}},
         {},
         0},
        {"usage-month-garbage",
         R"({"volcengineUsageMonth":"November","volcengineUsageCharacters":-9})",
         Json{{"volcengineUsageMonth", ""}, {"volcengineUsageCharacters", 0}},
         {},
         0},
        {"theme-id-kept",
         R"({"candidateTheme":"claude"})",
         Json{{"candidateTheme", "claude"}},
         {},
         0},        {"builtin-overrides-non-object",
         R"({"builtinThemeOverrides":[1,2]})",
         Json{{"builtinThemeOverrides", Json::object()}},
         {},
         0},
        {"builtin-overrides-unknown-and-non-object-values",
         R"({"builtinThemeOverrides":{"my-theme":{"name":"x"},"claude":7,"grok":{}}})",
         Json{{"builtinThemeOverrides", Json::object()}},
         {},
         0},
        {"builtin-overrides-kept-without-id",
         R"({"builtinThemeOverrides":{"claude":{"id":"mine","light":{"highlight":1218922}}}})",
         Json{{"builtinThemeOverrides",
               Json{{"claude", Json{{"light", Json{{"highlight", 1218922}}}}}}}},
         {},
         0},
        {"herdr-selection-and-override-kept",
         R"({"candidateTheme":"herdr","builtinThemeOverrides":{"herdr":{"typography":{"fontSize":16}}}})",
         Json{{"candidateTheme", "herdr"},
              {"builtinThemeOverrides", Json{{"herdr", Json{{"typography", Json{{"fontSize", 16}}}}}}}},
         {},
         0},
        {"builtin-overrides-id-only-patch-dropped",
         R"({"builtinThemeOverrides":{"witch":{"id":"other"}}})",
         Json{{"builtinThemeOverrides", Json::object()}},
         {},
         0},
        {"builtin-overrides-dark-null-kept",
         R"({"builtinThemeOverrides":{"claude":{"dark":null}}})",
         Json{{"builtinThemeOverrides", Json{{"claude", Json{{"dark", nullptr}}}}}},
         {},
         0},
        {"theme-id-empty-falls-back",
         R"({"candidateTheme":""})",
         Json{{"candidateTheme", "rime-macos-like"}},
         {},
         0},
        {"user-themes-non-objects-dropped",
         R"({"userCandidateThemes":[{"id":"mine"},7,"text"]})",
         Json{{"userCandidateThemes", Json::array({Json{{"id", "mine"}}})}},
         {},
         0},
        {"unknown-keys-preserved",
         R"({"schemaVersion":2,"windowsApplicationMetadata":{"code.exe":"Code"},"applications":{"com.a":"english"}})",
         Json{{"windowsApplicationMetadata", Json{{"code.exe", "Code"}}},
              {"applications", Json{{"com.a", "english"}}}},
         {},
         0},
        {"bool-wrong-type-keeps-default",
         R"({"recording":"yes","glossEnabled":null})",
         Json{{"recording", true}, {"glossEnabled", true}},
         {},
         0},
        {"bool-explicit-false",
         R"({"recording":false,"englishCandidatesEnabled":false})",
         Json{{"recording", false}, {"englishCandidatesEnabled", false}},
         {},
         0},
        {"candidate-layout-defaults",
         R"({})",
         Json{{"candidateLayout", "vertical"}, {"horizontalPageSize", 7},
              {"verticalPageSize", 9}},
         {},
         0},
        {"candidate-layout-horizontal-clamp",
         R"({"candidateLayout":"wide","horizontalPageSize":12})",
         Json{{"candidateLayout", "vertical"}, {"horizontalPageSize", 9}},
         {},
         0},
        {"vertical-page-size-missing-defaults-9",
         R"({"schemaVersion":2,"candidateLayout":"horizontal","horizontalPageSize":5})",
         Json{{"candidateLayout", "horizontal"}, {"horizontalPageSize", 5},
              {"verticalPageSize", 9}},
         {},
         0},
        {"vertical-page-size-clamped-into-range",
         R"({"schemaVersion":2,"verticalPageSize":12})",
         Json{{"verticalPageSize", 9}},
         {},
         0},
        {"vertical-page-size-low-clamped",
         R"({"schemaVersion":2,"verticalPageSize":2})",
         Json{{"verticalPageSize", 4}},
         {},
         0},
        {"vertical-page-size-wrong-type-dropped",
         R"({"schemaVersion":2,"verticalPageSize":"many"})",
         Json{{"verticalPageSize", 9}},
         {},
         0},
        {"vertical-page-size-valid-preserved",
         R"({"schemaVersion":2,"candidateLayout":"vertical","verticalPageSize":5})",
         Json{{"candidateLayout", "vertical"}, {"verticalPageSize", 5}},
         {},
         0},
        {"candidate-renderer-legacy-missing-defaults-bitmap",
         R"({"schemaVersion":2,"candidateLayout":"horizontal"})",
         Json{{"candidateRenderer", "bitmap"}, {"schemaVersion", 2}},
         {},
         0},
        {"candidate-renderer-schema1-migration-defaults-bitmap",
         R"({"schemaVersion":1,"learningTranslationEnabled":false,"candidateRenderer":"native"})",
         Json{{"schemaVersion", 2}, {"learningTranslationEnabled", false},
              {"candidateRenderer", "bitmap"}},
         {"learningTranslationBackend"},
         1},
        {"candidate-renderer-invalid-falls-back-bitmap",
         R"({"schemaVersion":2,"candidateRenderer":"native"})",
         Json{{"candidateRenderer", "bitmap"}},
         {},
         0},
        {"candidate-renderer-wrong-type-falls-back-bitmap",
         R"({"candidateRenderer":true})",
         Json{{"candidateRenderer", "bitmap"}},
         {},
         0},
        {"candidate-renderer-system-preserved",
         R"({"candidateRenderer":"system"})",
         Json{{"candidateRenderer", "system"}},
         {},
         0},
        {"candidate-layout-horizontal-valid",
         R"({"candidateLayout":"horizontal","horizontalPageSize":5})",
         Json{{"candidateLayout", "horizontal"}, {"horizontalPageSize", 5}},
         {},
         0},
        {"lite-mode-absent-defaults-off",
         R"({"schemaVersion":2,"candidateFontSize":14})",
         Json{{"liteModeEnabled", false}, {"modeOnboardingCompleted", false}},
         {},
         0},
        {"lite-mode-enabled-preserved",
         R"({"liteModeEnabled":true,"modeOnboardingCompleted":true})",
         Json{{"liteModeEnabled", true}, {"modeOnboardingCompleted", true}},
         {},
         0},
        {"lite-mode-enabled-does-not-touch-gloss",
         R"({"glossEnabled":true,"liteModeEnabled":true})",
         Json{{"glossEnabled", true}, {"liteModeEnabled", true}},
         {},
         0},
        {"lite-mode-wrong-types-fall-back-off",
         R"({"liteModeEnabled":"yes","modeOnboardingCompleted":1})",
         Json{{"liteModeEnabled", false}, {"modeOnboardingCompleted", false}},
         {},
         0},
        {"lite-mode-schema1-migration-keeps-flags",
         R"({"schemaVersion":1,"liteModeEnabled":true,"modeOnboardingCompleted":true})",
         Json{{"schemaVersion", 2}, {"liteModeEnabled", true},
              {"modeOnboardingCompleted", true}, {"learningTranslationEnabled", false}},
         {"learningTranslationBackend"},
         1},
    };

    for (const Case &test : cases) runCase(test);

    // 方案 ID 与枚举的映射只有一份：每个 ID 往返一致，未知 ID／数值都回小鹤。
    for (const char *id : {"xiaohe", "fullPinyin", "ziranma", "mspy", "abc", "ziguang",
                          "pinyinjiajia", "gb"}) {
        check(std::strcmp(gc_scheme_id(gc_scheme_from_id(id)), id) == 0, "scheme-id-roundtrip",
              std::string("方案 ID 往返不一致：") + id);
    }
    check(gc_scheme_from_id("doublePinyin") == GC_SCHEME_XIAOHE, "scheme-id-unknown-id",
          "未知 ID 应回退小鹤");
    check(gc_scheme_from_id(nullptr) == GC_SCHEME_XIAOHE, "scheme-id-null", "NULL 应回退小鹤");
    check(std::strcmp(gc_scheme_id(99), "xiaohe") == 0, "scheme-id-unknown-value",
          "未知数值应回退小鹤");

    if (failures == 0) {
        std::printf("settings contract: %zu cases passed\n", cases.size());
        return 0;
    }
    std::fprintf(stderr, "settings contract: %d 项失败\n", failures);
    return 1;
}
