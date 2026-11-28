import Testing
import ZegCore

@Test func versionIsSemantic() {
  #expect(zegVersion.wholeMatch(of: /\d+\.\d+\.\d+(-[0-9A-Za-z.]+)?/) != nil)
}
