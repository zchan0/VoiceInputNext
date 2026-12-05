import Testing
@testable import VoiceInputNextCore

@Suite("DefaultTextPostProcessor")
struct TextPostProcessorTests {
    let processor = DefaultTextPostProcessor()

    @Test("Cleans SpeechTranscriber spaces before CJK punctuation and adds Pangu spacing")
    func punctuationAndPanguSpacing() {
        let raw = RecognitionResult(text: "测试一下 test helloword Morning今天早安 ，你在干嘛 ？")
        let ctx = PostProcessContext(
            enablePausePunctuation: false,
            enablePanguSpacing: true,
            dictionary: .starter
        )
        let out = processor.processSync(raw, context: ctx)
        #expect(out == "测试一下 test Hello world Morning 今天早安，你在干嘛？")
    }

    @Test("Inserts Chinese comma when pause exceeds threshold and punctuation is absent")
    func pauseAwarePunctuationCJK() {
        let tokens = [
            TimedToken(text: "测试一下", startSeconds: 0.0, endSeconds: 0.6),
            TimedToken(text: "说点中文", startSeconds: 1.25, endSeconds: 1.9),
            TimedToken(text: "今天天气很好", startSeconds: 2.0, endSeconds: 2.8),
        ]
        let raw = RecognitionResult(text: "测试一下说点中文今天天气很好", tokens: tokens)
        let ctx = PostProcessContext(
            enablePausePunctuation: true,
            pauseThresholdSeconds: 0.55,
            enablePanguSpacing: true,
            dictionary: .empty
        )
        let out = processor.processSync(raw, context: ctx)
        #expect(out == "测试一下，说点中文今天天气很好")
    }

    @Test("Does not double-punctuate when punctuation already exists at pause boundary")
    func pauseNoDoublePunctuation() {
        let tokens = [
            TimedToken(text: "你好，", startSeconds: 0.0, endSeconds: 0.5),
            TimedToken(text: "世界", startSeconds: 1.4, endSeconds: 1.9),
        ]
        let raw = RecognitionResult(text: "你好，世界", tokens: tokens)
        let ctx = PostProcessContext(enablePausePunctuation: true, pauseThresholdSeconds: 0.55)
        #expect(processor.processSync(raw, context: ctx) == "你好，世界")
    }

    @Test("Dictionary ASCII word boundaries do not corrupt unrelated words")
    func dictionaryWordBoundaries() {
        let dict = PersonalDictionary(
            hotwords: [],
            replacements: [
                "go": "Go",
                "Hello word": "Hello world",
            ]
        )
        let raw = RecognitionResult(text: "good morning，测试一下Hello word和go语言")
        let ctx = PostProcessContext(enablePausePunctuation: false, enablePanguSpacing: true, dictionary: dict)
        let out = processor.processSync(raw, context: ctx)
        #expect(out == "good morning，测试一下 Hello world 和 Go 语言")
    }

    @Test("Default pause threshold ignores brief mid-sentence pauses and punctuates real pauses")
    func defaultPauseThresholdAndShortClauseGuard() {
        let tokens = [
            TimedToken(text: "我", startSeconds: 0.0, endSeconds: 0.2),
            // Pause 1.1s after a 1-char opener ("我") should NOT insert an awkward comma.
            TimedToken(text: "觉得今天", startSeconds: 1.3, endSeconds: 1.9),
            // Brief 0.65s thinking pause (< 0.90s default) should NOT insert a comma.
            TimedToken(text: "天气不错", startSeconds: 2.55, endSeconds: 3.1),
            // Longer 1.0s pause (>= 0.90s default) after a full clause SHOULD insert a comma.
            TimedToken(text: "出去走走吧", startSeconds: 4.1, endSeconds: 4.8),
        ]
        let raw = RecognitionResult(text: "我觉得今天天气不错出去走走吧", tokens: tokens)
        let ctx = PostProcessContext(enablePausePunctuation: true, enablePanguSpacing: true, dictionary: .empty)
        let out = processor.processSync(raw, context: ctx)
        #expect(out == "我觉得今天天气不错，出去走走吧")
    }

    @Test("Pangu spacing can be toggled off cleanly")
    func panguDisabled() {
        let raw = RecognitionResult(text: "测试一下test今天早安 ，你在干嘛 ？")
        let ctx = PostProcessContext(enablePausePunctuation: false, enablePanguSpacing: false, dictionary: .empty)
        let out = processor.processSync(raw, context: ctx)
        #expect(out == "测试一下test今天早安，你在干嘛？")
    }
}
