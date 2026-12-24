// HiddenLexers — macOS port of the Windows Notepad++ plugin (pryrt, GPL-3).
// Lets users enable "hidden" Lexilla lexers the editor ships but doesn't
// activate: plugins/Config/HiddenLexers/HiddenLexers.json maps extensions to a
// lexer name plus per-style colors/fontStyle, 9 keyword lists and lexer
// properties; applied via NPPM_CREATELEXER + SCI_SETILEXER on every buffer
// activation / language change.
//
// Port notes vs. the Windows source:
//  * NPPM_CREATELEXER takes a UTF-8 char* name on this host (Windows sends
//    wchar_t*). The host statically links the FULL Lexilla, so any Lexilla
//    lexer name resolves.
//  * HOST GATING: public 1.1.4 defines NPPM_CREATELEXER in the header but
//    does not dispatch it (returns 0). The plugin then no-ops gracefully and
//    says so once in the status bar; it is fully functional on host 1.1.5+
//    (gate in code, per fleet doctrine — never raise npp-min for this).
//  * Editor default colors come from SCI_STYLEGETFORE/BACK(STYLE_DEFAULT) of
//    the live view — version-agnostic and theme-correct, where Windows asks
//    NPPM_GETEDITORDEFAULT*COLOR (also missing on 1.1.4 here).
//  * Styles are re-asserted on NPPN_WORDSTYLESUPDATED / NPPN_DARKMODECHANGED
//    so theme switches don't leave stale colors (self-styling fleet rule).
//  * Views are per tab on this host, so the per-activation re-apply model
//    (already upstream's model) is exactly right.
//  * Win32 About dialog → NSAlert; config path pluginsConfig/HiddenLexers/.
#import <Cocoa/Cocoa.h>
#include "Scintilla.h"
#include "ILexer.h"
#include "NppPluginInterfaceMac.h"
#include "json.hpp"
#include <array>
#include <cstring>
#include <fstream>
#include <map>
#include <string>

namespace {

constexpr char PLUGIN_NAME[] = "HiddenLexers";
constexpr char PLUGIN_VERSION[] = "1.0.0";

NppData nppData;
FuncItem funcItem[4];
bool g_warnedNoCreateLexer = false;

struct StyleInfo {
    std::string fgColor, bgColor, fontStyle = "0";
    bool isBold = false, isItalic = false, isUnderline = false, isEOLFilled = false;
};
using StylerMap = std::map<std::string, StyleInfo>;

std::map<std::string, std::string> g_ext2lexer;             // ext (no dot) → lexer name
std::map<std::string, StylerMap> g_styles;                  // lexer → styleKey → info
std::map<std::string, std::array<std::string, 9>> g_keywords;
std::map<std::string, std::map<std::string, std::string>> g_options;
std::string g_jsonPath;

intptr_t npp(uint32_t msg, uintptr_t w = 0, intptr_t l = 0) {
    return nppData._sendMessage(nppData._nppHandle, msg, w, l);
}
NppHandle curSci() {
    int which = -1;
    npp(NPPM_GETCURRENTSCINTILLA, 0, (intptr_t)&which);
    if (which == -1) return 0;
    return which == 0 ? nppData._scintillaMainHandle : nppData._scintillaSecondHandle;
}
intptr_t sci(NppHandle h, uint32_t msg, uintptr_t w = 0, intptr_t l = 0) {
    return nppData._sendMessage(h, msg, w, l);
}

void alertError(NSString *title, const std::string &msg) {
    NSAlert *a = [[NSAlert alloc] init];
    a.alertStyle = NSAlertStyleCritical;
    a.messageText = title;
    a.informativeText = [NSString stringWithUTF8String:msg.c_str()] ?: @"";
    [a runModal];
}

const char *kDefaultJson = R"myMultiLineJSON({
    "extensions": {
        "adoc": "asciidoc",
        "md": "markdown",
        "markdown": "markdown",
        "stata": "stata",
        "do": "stata"
    },
    "lexers": {
        "asciidoc": {
            "0  SCE_ASCIIDOC_DEFAULT":        { "fgColor": "", "bgColor": "", "fontStyle": "0" },
            "1  SCE_ASCIIDOC_STRONG1":        { "fgColor": "224466", "bgColor": "", "fontStyle": "1" },
            "2  SCE_ASCIIDOC_STRONG2":        { "fgColor": "224466", "bgColor": "", "fontStyle": "5" },
            "3  SCE_ASCIIDOC_EM1":            { "fgColor": "663300", "bgColor": "", "fontStyle": "2" },
            "4  SCE_ASCIIDOC_EM2":            { "fgColor": "663300", "bgColor": "", "fontStyle": "6" },
            "5  SCE_ASCIIDOC_HEADER1":        { "fgColor": "FFFFFF", "bgColor": "A2B6BF", "fontStyle": "1", "eolFilled": "1" },
            "6  SCE_ASCIIDOC_HEADER2":        { "fgColor": "336193", "bgColor": "DFEAF4", "fontStyle": "1", "eolFilled": "1" },
            "7  SCE_ASCIIDOC_HEADER3":        { "fgColor": "0080C0", "bgColor": "F0F9FF", "fontStyle": "1", "eolFilled": "1" },
            "8  SCE_ASCIIDOC_HEADER4":        { "fgColor": "007F7F", "bgColor": "", "fontStyle": "1", "eolFilled": "1" },
            "9  SCE_ASCIIDOC_HEADER5":        { "fgColor": "408080", "bgColor": "", "fontStyle": "1", "eolFilled": "1" },
            "10 SCE_ASCIIDOC_HEADER6":        { "fgColor": "5183C4", "bgColor": "", "fontStyle": "1", "eolFilled": "1" },
            "11 SCE_ASCIIDOC_ULIST_ITEM":     { "fgColor": "555555", "bgColor": "", "fontStyle": "0" },
            "12 SCE_ASCIIDOC_OLIST_ITEM":     { "fgColor": "555555", "bgColor": "", "fontStyle": "0" },
            "13 SCE_ASCIIDOC_BLOCKQUOTE":     { "fgColor": "A46000", "bgColor": "FFFFC0", "fontStyle": "0" },
            "14 SCE_ASCIIDOC_LINK":           { "fgColor": "0000AA", "bgColor": "", "fontStyle": "4" },
            "15 SCE_ASCIIDOC_CODEBK":         { "fgColor": "EEEEEE", "bgColor": "000088", "fontStyle": "0" },
            "16 SCE_ASCIIDOC_PASSBK":         { "fgColor": "EEEEEE", "bgColor": "000088", "fontStyle": "0" },
            "17 SCE_ASCIIDOC_COMMENT":        { "fgColor": "008000", "bgColor": "", "fontStyle": "0" },
            "18 SCE_ASCIIDOC_COMMENTBK":      { "fgColor": "008000", "bgColor": "", "fontStyle": "0" },
            "19 SCE_ASCIIDOC_LITERAL":        { "fgColor": "EEEEEE", "bgColor": "000088", "fontStyle": "0" },
            "20 SCE_ASCIIDOC_LITERALBK":      { "fgColor": "EEEEEE", "bgColor": "000088", "fontStyle": "0" },
            "21 SCE_ASCIIDOC_ATTRIB":         { "fgColor": "CC00CC", "bgColor": "", "fontStyle": "0" },
            "22 SCE_ASCIIDOC_ATTRIBVAL":      { "fgColor": "CC00CC", "bgColor": "DDDDDD", "fontStyle": "1" },
            "23 SCE_ASCIIDOC_MACRO":          { "fgColor": "CC8800", "bgColor": "", "fontStyle": "2" },
            "options": {},
            "keywords": [ "", "", "", "", "", "", "", "", "" ]
        },
        "markdown": {
            "0  SCE_MARKDOWN_DEFAULT"    : { "fgColor": "", "bgColor": "", "fontStyle": "0" },
            "1  SCE_MARKDOWN_LINE_BEGIN" : { "fgColor": "DADADA", "bgColor": "FF0000", "fontStyle": "0" },
            "2  SCE_MARKDOWN_STRONG1"    : { "fgColor": "224466", "bgColor": "", "fontStyle": "1" },
            "3  SCE_MARKDOWN_STRONG2"    : { "fgColor": "224466", "bgColor": "", "fontStyle": "5" },
            "4  SCE_MARKDOWN_EM1"        : { "fgColor": "663300", "bgColor": "", "fontStyle": "2" },
            "5  SCE_MARKDOWN_EM2"        : { "fgColor": "663300", "bgColor": "", "fontStyle": "6" },
            "6  SCE_MARKDOWN_HEADER1"    : { "fgColor": "FFFFFF", "bgColor": "A2B6BF", "fontStyle": "1", "eolFilled": "1" },
            "7  SCE_MARKDOWN_HEADER2"    : { "fgColor": "336193", "bgColor": "DFEAF4", "fontStyle": "1", "eolFilled": "1" },
            "8  SCE_MARKDOWN_HEADER3"    : { "fgColor": "0080C0", "bgColor": "F0F9FF", "fontStyle": "1", "eolFilled": "1" },
            "9  SCE_MARKDOWN_HEADER4"    : { "fgColor": "007F7F", "bgColor": "", "fontStyle": "1", "eolFilled": "1" },
            "10 SCE_MARKDOWN_HEADER5"    : { "fgColor": "408080", "bgColor": "", "fontStyle": "1", "eolFilled": "1" },
            "11 SCE_MARKDOWN_HEADER6"    : { "fgColor": "5183C4", "bgColor": "", "fontStyle": "1", "eolFilled": "1" },
            "12 SCE_MARKDOWN_PRECHAR"    : { "fgColor": "", "bgColor": "", "fontStyle": "0" },
            "13 SCE_MARKDOWN_ULIST_ITEM" : { "fgColor": "555555", "bgColor": "", "fontStyle": "0" },
            "14 SCE_MARKDOWN_OLIST_ITEM" : { "fgColor": "555555", "bgColor": "", "fontStyle": "0" },
            "15 SCE_MARKDOWN_BLOCKQUOTE" : { "fgColor": "A46000", "bgColor": "FFFFC0", "fontStyle": "0" },
            "16 SCE_MARKDOWN_STRIKEOUT"  : { "fgColor": "888888", "bgColor": "", "fontStyle": "0" },
            "17 SCE_MARKDOWN_HRULE"      : { "fgColor": "FFFFFF", "bgColor": "FFC040", "fontStyle": "0" },
            "18 SCE_MARKDOWN_LINK"       : { "fgColor": "0000AA", "bgColor": "", "fontStyle": "4" },
            "19 SCE_MARKDOWN_CODE"       : { "fgColor": "EEEEEE", "bgColor": "000088", "fontStyle": "0" },
            "20 SCE_MARKDOWN_CODE2"      : { "fgColor": "EEEEEE", "bgColor": "000088", "fontStyle": "0" },
            "21 SCE_MARKDOWN_CODEBK"     : { "fgColor": "EEEEEE", "bgColor": "000088", "fontStyle": "0" },
            "options": { "lexer.markdown.header.eolfill": "1" },
            "keywords": [ "", "", "", "", "", "", "", "", "" ]
        },
        "stata": {
            "0  SCE_STATA_DEFAULT"        : { "fgColor": "", "bgColor": "", "fontStyle": "0", "eolFilled": "0" },
            "1  SCE_STATA_COMMENT"        : { "fgColor": "008000", "bgColor": "", "fontStyle": "0" },
            "2  SCE_STATA_COMMENTLINE"    : { "fgColor": "008000", "bgColor": "", "fontStyle": "0" },
            "3  SCE_STATA_COMMENTBLOCK"   : { "fgColor": "008000", "bgColor": "", "fontStyle": "0" },
            "4  SCE_STATA_NUMBER"         : { "fgColor": "FF0000", "bgColor": "", "fontStyle": "0" },
            "5  SCE_STATA_OPERATOR"       : { "fgColor": "000080", "bgColor": "", "fontStyle": "0" },
            "6  SCE_STATA_IDENTIFIER"     : { "fgColor": "000000", "bgColor": "", "fontStyle": "0" },
            "7  SCE_STATA_STRING"         : { "fgColor": "808080", "bgColor": "", "fontStyle": "0" },
            "8  SCE_STATA_TYPE"           : { "fgColor": "FF8000", "bgColor": "", "fontStyle": "0" },
            "9  SCE_STATA_WORD"           : { "fgColor": "0000FF", "bgColor": "", "fontStyle": "0" },
            "10 SCE_STATA_GLOBAL_MACRO"   : { "fgColor": "FF00FF", "bgColor": "", "fontStyle": "0" },
            "11 SCE_STATA_MACRO"          : { "fgColor": "FF00FF", "bgColor": "", "fontStyle": "0" },
            "options": {},
            "keywords": [
                "anova by ci clear correlate describe diagplot drop edit exit gen generate graph help if infile input list log lookup oneway pcorr plot predict qnorm regress replace save sebarr set sort stem summ summarize tab tabulate test ttest use",
                "byte int long float double strL str",
                "", "", "", "", "", "", ""
            ]
        }
    }
}
)myMultiLineJSON";

// ── config loading ──────────────────────────────────────────────────────────

bool ensureConfigExists() {
    char dir[2048] = {};
    npp(NPPM_GETPLUGINSCONFIGDIR, sizeof(dir), (intptr_t)dir);
    if (!dir[0]) return false;
    NSString *myDir = [NSString stringWithFormat:@"%s/%s", dir, PLUGIN_NAME];
    [[NSFileManager defaultManager] createDirectoryAtPath:myDir
                              withIntermediateDirectories:YES attributes:nil error:nil];
    g_jsonPath = std::string(myDir.UTF8String) + "/" + PLUGIN_NAME + ".json";
    if ([[NSFileManager defaultManager] fileExistsAtPath:@(g_jsonPath.c_str())]) return true;
    NSData *d = [NSData dataWithBytes:kDefaultJson length:strlen(kDefaultJson)];
    return [d writeToFile:@(g_jsonPath.c_str()) atomically:YES];
}

bool parseConfigJson() {
    std::ifstream fstr(g_jsonPath);
    nlohmann::json cfg = nlohmann::json::parse(fstr);

    if (!cfg.contains("extensions") || !cfg["extensions"].is_object())
        throw std::runtime_error("JSON must contain 'extensions' object");
    if (!cfg.contains("lexers") || !cfg["lexers"].is_object())
        throw std::runtime_error("JSON must contain 'lexers' object");

    decltype(g_ext2lexer) ext2lexer;
    decltype(g_styles) styles;
    decltype(g_keywords) keywords;
    decltype(g_options) options;

    for (const auto &item : cfg["extensions"].items()) {
        if (!item.value().is_string())
            throw std::runtime_error("JSON 'extensions' must contain 'ext': 'lexerName' string-pairs\nProblem with " + item.key());
        ext2lexer[item.key()] = item.value().get<std::string>();
    }

    for (const auto &oLex : cfg["lexers"].items()) {
        if (!oLex.value().is_object())
            throw std::runtime_error("JSON 'lexers' must contain 'lexerName': {...} pairs\nProblem with " + oLex.key());
        const std::string lexerName = oLex.key();
        StylerMap styler;
        for (const auto &stylePair : oLex.value().items()) {
            if (!(stylePair.value().is_object() || stylePair.value().is_array()))
                throw std::runtime_error("JSON lexer info must contain 'styleID': {...} or 'options': {...} or 'keywords': [] pairs\nProblem with lexer=" + lexerName + " key=" + stylePair.key());
            if (stylePair.key() == "options") {
                if (!stylePair.value().is_object())
                    throw std::runtime_error("JSON lexer options must be an object of \"variable\": \"value\" pairs\nProblem with lexer=" + lexerName);
                for (const auto &opt : stylePair.value().items())
                    options[lexerName][opt.key()] = opt.value().get<std::string>();
            } else if (stylePair.key() == "keywords") {
                if (!stylePair.value().is_array())
                    throw std::runtime_error("JSON lexer keywords must be an array of strings\nProblem with lexer=" + lexerName);
                for (const auto &kw : stylePair.value().items()) {
                    unsigned long idx = std::stoul(kw.key(), nullptr, 10);
                    if (idx > 8)
                        throw std::runtime_error("JSON lexer keywords must contain an array of 9 strings\nProblem with lexer=" + lexerName + " idx=" + kw.key());
                    keywords[lexerName][idx] = kw.value().get<std::string>();
                }
            } else {   // an actual style row
                StyleInfo info;
                for (const auto &attr : stylePair.value().items()) {
                    std::string v = attr.value().get<std::string>();
                    if (attr.key() == "fgColor") info.fgColor = v;
                    else if (attr.key() == "bgColor") info.bgColor = v;
                    else if (attr.key() == "eolFilled") info.isEOLFilled = std::stoi(v.empty() ? "0" : v) != 0;
                    else if (attr.key() == "fontStyle") {
                        if (v.empty()) v = "0";
                        info.fontStyle = v;
                        int val = std::stoi(v);
                        info.isBold = val & 0x01;
                        info.isItalic = val & 0x02;
                        info.isUnderline = val & 0x04;
                    }
                }
                styler[stylePair.key()] = info;
            }
        }
        styles[lexerName] = std::move(styler);
    }

    g_ext2lexer = std::move(ext2lexer);
    g_styles = std::move(styles);
    g_keywords = std::move(keywords);
    g_options = std::move(options);
    return true;
}

// ── lexer application ───────────────────────────────────────────────────────

void setColors(NppHandle h, const std::string &lexerName) {
    auto it = g_styles.find(lexerName);
    if (it == g_styles.end()) return;

    auto rrggbb2bgr = [](const std::string &rrggbb) -> unsigned long {
        if (rrggbb.size() < 6) return 0;
        std::string bbggrr = { rrggbb[4], rrggbb[5], rrggbb[2], rrggbb[3], rrggbb[0], rrggbb[1] };
        return std::stoul(bbggrr, nullptr, 16);
    };

    // Editor theme defaults straight from the live view's STYLE_DEFAULT —
    // correct for light AND dark themes, on every host version.
    intptr_t defFG = sci(h, SCI_STYLEGETFORE, STYLE_DEFAULT);
    intptr_t defBG = sci(h, SCI_STYLEGETBACK, STYLE_DEFAULT);

    for (const auto &row : it->second) {
        unsigned long styleID = std::stoul(row.first, nullptr, 10);
        const StyleInfo &s = row.second;
        intptr_t fg = s.fgColor.empty() ? defFG : (intptr_t)rrggbb2bgr(s.fgColor);
        intptr_t bg = s.bgColor.empty() ? defBG : (intptr_t)rrggbb2bgr(s.bgColor);
        sci(h, SCI_STYLESETFORE, styleID, fg);
        sci(h, SCI_STYLESETBACK, styleID, bg);
        sci(h, SCI_STYLESETBOLD, styleID, s.isBold);
        sci(h, SCI_STYLESETITALIC, styleID, s.isItalic);
        sci(h, SCI_STYLESETUNDERLINE, styleID, s.isUnderline);
        sci(h, SCI_STYLESETEOLFILLED, styleID, s.isEOLFilled);
    }
}

void setKeywords(NppHandle h, const std::string &lexerName) {
    auto it = g_keywords.find(lexerName);
    if (it == g_keywords.end()) return;
    for (uintptr_t i = 0; i < 9; i++)
        sci(h, SCI_SETKEYWORDS, i, (intptr_t)it->second[i].c_str());
}

void setOptions(NppHandle h, const std::string &lexerName) {
    auto it = g_options.find(lexerName);
    if (it == g_options.end()) return;
    for (const auto &opt : it->second)
        sci(h, SCI_SETPROPERTY, (uintptr_t)opt.first.c_str(), (intptr_t)opt.second.c_str());
}

void applyLexer(NppHandle h, const std::string &lexerName) {
    // Must be created every time: SCI_SETILEXER transfers ownership of the
    // ILexer5* to the view (upstream found caching fails too).
    intptr_t iLexer = npp(NPPM_CREATELEXER, 0, (intptr_t)lexerName.c_str());
    if (!iLexer) {
        // Host 1.1.4 defines but does not dispatch NPPM_CREATELEXER → 0.
        // Say so once; fully functional from host 1.1.5.
        if (!g_warnedNoCreateLexer) {
            g_warnedNoCreateLexer = true;
            npp(NPPM_SETSTATUSBAR, STATUSBAR_DOC_TYPE,
                (intptr_t)"HiddenLexers needs Nextpad++ 1.1.5 (NPPM_CREATELEXER)");
        }
        return;
    }
    sci(h, SCI_SETILEXER, 0, iLexer);
    setColors(h, lexerName);
    setKeywords(h, lexerName);
    setOptions(h, lexerName);
    npp(NPPM_SETSTATUSBAR, STATUSBAR_DOC_TYPE, (intptr_t)lexerName.c_str());
    sci(h, SCI_COLOURISE, 0, -1);
}

// On buffer activation / language change: if the file's extension is mapped,
// apply the hidden lexer to the (per-tab) current view.
void checkLexers() {
    NppHandle h = curSci();
    if (!h) return;

    char name[1024] = {};
    npp(NPPM_GETFILENAME, sizeof(name), (intptr_t)name);
    std::string fname(name);
    size_t dot = fname.find_last_of('.');
    if (dot == std::string::npos || dot + 1 >= fname.size()) return;
    std::string ext = fname.substr(dot + 1);

    auto it = g_ext2lexer.find(ext);
    if (it != g_ext2lexer.end())
        applyLexer(h, it->second);
}

bool launch() {
    if (!ensureConfigExists()) return false;
    try {
        if (!parseConfigJson()) return false;
    } catch (nlohmann::json::exception &e) {
        alertError(@"HiddenLexers: JSON Error", std::string("JSON Error in HiddenLexers config: ") + e.what());
        return false;
    } catch (std::exception &e) {
        alertError(@"HiddenLexers: Config Error", std::string("Error in HiddenLexers config: ") + e.what());
        return false;
    }
    checkLexers();   // update the current view right away
    return true;
}

// FILESAVED: when the saved buffer IS the config file, reread it.
void checkSavedJson(uintptr_t bufferID) {
    if (g_jsonPath.empty()) return;
    char path[2048] = {};
    npp(NPPM_GETFULLPATHFROMBUFFERID, bufferID, (intptr_t)path);
    if (!path[0]) return;
    char ra[PATH_MAX] = {}, rb[PATH_MAX] = {};
    const char *a = realpath(path, ra) ? ra : path;
    const char *b = realpath(g_jsonPath.c_str(), rb) ? rb : g_jsonPath.c_str();
    if (strcmp(a, b) == 0) launch();
}

// ── menu commands ───────────────────────────────────────────────────────────

void cmdEditJson() {
    if (!g_jsonPath.empty())
        npp(NPPM_DOOPEN, 0, (intptr_t)g_jsonPath.c_str());
}
void cmdReloadJson() { launch(); }
void cmdAbout() {
    NSAlert *a = [[NSAlert alloc] init];
    a.alertStyle = NSAlertStyleInformational;
    a.messageText = [NSString stringWithFormat:@"HiddenLexers %s", PLUGIN_VERSION];
    a.informativeText =
        @"Enables 'hidden' Lexilla lexers that the editor ships but doesn't activate.\n\n"
        @"Edit plugins/Config/HiddenLexers/HiddenLexers.json to map file extensions to a "
        @"lexer name with per-style colors, keyword lists and lexer properties, then use "
        @"'Reread Config' (rereads automatically when the JSON is saved in Nextpad++).\n\n"
        @"macOS port of the Windows plugin by pryrt (GPL-3).\n"
        @"Requires Nextpad++ 1.1.5 for NPPM_CREATELEXER.";
    [a runModal];
}

void setCommand(size_t i, const char *name, PFUNCPLUGINCMD f) {
    strncpy(funcItem[i]._itemName, name, sizeof(funcItem[i]._itemName) - 1);
    funcItem[i]._pFunc = f;
    funcItem[i]._init2Check = false;
    funcItem[i]._pShKey = nullptr;
}

} // namespace

NPP_EXPORT void setInfo(struct NppData data) {
    nppData = data;
    setCommand(0, "Edit Config File: HiddenLexers.json", cmdEditJson);
    setCommand(1, "Reread Config", cmdReloadJson);
    setCommand(2, "---", nullptr);
    setCommand(3, "About HiddenLexers", cmdAbout);
}
NPP_EXPORT const char *getName(void) { return PLUGIN_NAME; }
NPP_EXPORT struct FuncItem *getFuncsArray(int *count) {
    *count = (int)(sizeof(funcItem) / sizeof(funcItem[0]));
    return funcItem;
}
NPP_EXPORT void beNotified(SCNotification *n) {
    if (!n) return;
    switch (n->nmhdr.code) {
        case NPPN_READY:
            launch();   // config + first apply (startup tab gets no BUFFERACTIVATED)
            break;
        case NPPN_LANGCHANGED:
        case NPPN_BUFFERACTIVATED:
            checkLexers();
            break;
        case NPPN_WORDSTYLESUPDATED:
        case NPPN_DARKMODECHANGED:
            checkLexers();   // re-assert styles for the new theme
            break;
        case NPPN_FILESAVED:
            checkSavedJson((uintptr_t)n->nmhdr.idFrom);
            break;
    }
}
NPP_EXPORT intptr_t messageProc(uint32_t, uintptr_t, intptr_t) { return 1; }
