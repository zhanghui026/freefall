import Testing
@testable import FreefallCore

@Test func customRouter() {
    let model = "auto/gpt-6.3-astra"
    let spec = BrainLaunch.spec(provider: "Router", model: model)
    #expect(spec == "router:" + model)
    let recipients = Disclosure.recipients(provider: "Router", model: model, liveProvider: nil,
                                           openAIKey: false, brainSpecs: [spec])
    #expect(recipients == ["your router and its upstream providers"])
}
