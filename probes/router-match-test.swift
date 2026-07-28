import Foundation

// Exercise the matcher against the exact utterances from the log, plus the
// agentPrompt cases it must NOT swallow.
let nav: [(String, String)] = [
    ("Go to Slack.", "goSlack"),
    ("Can you open Slack?", "goSlack"),
    ("Can you go to GitHub?", "goGithub"),
    ("Can you go to Claude and agent?", "goAgents"),
    ("Can you go to Slack?", "goSlack"),
    ("go home", "goHome"),
    ("next repo", "nextRepo"),
    ("previous repo", "prevRepo"),
    ("next session", "nextSession"),
    ("scroll down", "scrollDown"),
    ("open this one", "openSession"),
]
let shouldNotMatch = [
    "what is failing on 6590",
    "summarise dimi's thread in slack and tell me if I need to reply",
    "why is the github action failing on the error pages PR",
    "Hello, how are you doing test",
    "fix the retry logic in the credit balance component",
]

var pass = 0, fail = 0
for (text, want) in nav {
    let got = RouterMatchProbe.match(text)?.rawValue ?? "nil"
    let ok = got == want
    ok ? (pass += 1) : (fail += 1)
    print("\(ok ? "PASS" : "FAIL") \(text.padding(toLength: 42, withPad: " ", startingAt: 0)) -> \(got)\(ok ? "" : "  want \(want)")")
}
print()
for text in shouldNotMatch {
    let got = RouterMatchProbe.match(text)
    let ok = got == nil
    ok ? (pass += 1) : (fail += 1)
    print("\(ok ? "PASS" : "FAIL") \(text.prefix(42).padding(toLength: 42, withPad: " ", startingAt: 0)) -> \(got?.rawValue ?? "model")")
}
print("\n\(pass) pass, \(fail) fail")
