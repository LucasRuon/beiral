import Testing
@testable import Beiral

@Suite struct ContactIndexTests {
    private func index(_ entries: (String, String)...) -> ContactIndex {
        var i = ContactIndex()
        for (h, n) in entries { i.add(h, name: n) }
        return i
    }

    @Test(arguments: ["+55 11 98765-4321", "(11) 98765-4321", "11 8765-4321", "011 98765-4321",
                      "0 15 11 98765-4321", "5511987654321", "0055 11 98765-4321", "98765-4321", "8765-4321"])
    func variantsMatchTheSameMobileNumber(_ saved: String) {
        #expect(index((saved, "Ana")).name(for: "+5511987654321") == "Ana")
    }

    @Test func sameSuffixInAnotherAreaCodeDoesNotChangeThePerson() {
        let i = index(("+55 11 98765-4321", "Ana"), ("+55 21 98765-4321", "Bruno"))
        #expect(i.name(for: "+5511987654321") == "Ana")
        #expect(i.name(for: "+5521987654321") == "Bruno")
        #expect(i.name(for: "+5531987654321") == nil)
    }

    @Test func fullNumberTakesPrecedenceOverNumberWithoutAreaCode() {
        let i = index(("98765-4321", "Sem DDD"), ("11 98765-4321", "Ana"))
        #expect(i.name(for: "+5511987654321") == "Ana")
    }

    @Test func ambiguousNumberWithoutAreaCodeShowsTheNumber() {
        let i = index(("98765-4321", "Ana"), ("8765-4321", "Bruno"))
        #expect(i.name(for: "+5511987654321") == nil)
        #expect(index(("98765-4321", "Ana"), ("8765-4321", "Ana")).name(for: "+5511987654321") == "Ana")
    }

    @Test func fixedPhoneDoesNotBecomeMobile() {
        let i = index(("+55 11 3333-4444", "Loja"))
        #expect(i.name(for: "+551133334444") == "Loja")
        #expect(i.name(for: "+5511933334444") == nil)
    }

    @Test func differentCountryDoesNotMatch() {
        #expect(index(("+1 415 555 1234", "Joe")).name(for: "+14155551234") == "Joe")
        #expect(index(("+44 20 7946 0958", "Tom")).name(for: "+12079460958") == nil)
    }

    @Test func shortNumberRequiresAnExactMatch() {
        let i = index(("29000", "Banco"))
        #expect(i.name(for: "29000") == "Banco")
        #expect(i.name(for: "9000") == nil)
        #expect(i.name(for: "+5511987629000") == nil)
    }

    @Test func emailMatchingIgnoresCase() {
        #expect(index(("Ana\u{40}Exemplo.com ", "Ana")).name(for: "ana\u{40}exemplo.com") == "Ana")
    }

    @Test func brazilianAreaCode55IsNotACountryCode() {
        #expect(index(("55 99876-5432", "Rita")).name(for: "+5555998765432") == "Rita")
    }

    @Test @MainActor func formattedPhoneNumberIsMatched() {
        #expect(MessagesStore.formatted("+5511987654321") == "(11) 98765-4321")
        #expect(MessagesStore.formatted("+551133334444") == "(11) 3333-4444")
        #expect(MessagesStore.formatted("+14155551234") == "+14155551234")
    }
}
