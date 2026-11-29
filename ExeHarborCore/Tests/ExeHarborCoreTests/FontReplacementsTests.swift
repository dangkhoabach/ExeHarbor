import Testing
@testable import ExeHarborCore

@Suite struct FontReplacementsTests {
    @Test func replacesTahomasFallbacksWithMacFonts() {
        let reg = FontReplacements.registry
        #expect(reg.contains("[HKEY_CURRENT_USER\\Software\\Wine\\Fonts\\Replacements]"))
        // The four Wine falls back to from Tahoma, each with a font every Mac has.
        #expect(reg.contains("\"MS UI Gothic\"=\"Hiragino Sans\""))
        #expect(reg.contains("\"SimSun\"=\"Heiti SC\""))
        #expect(reg.contains("\"PMingLiU\"=\"Heiti TC\""))
        // Last of them: also the symbols the others lack (✕), and Hangul.
        #expect(reg.contains("\"Gulim\"=\"Arial Unicode MS\""))
    }
}
