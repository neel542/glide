import Foundation

public enum Verdict: Equatable {
    case allow
    case confirm(String)  // a person must say yes
    case deny(String)
}

/// Safety rules enforced in code, whatever the model asks for.
public enum Guard {
    // shortcut: English button words only, so a commit button in another language is not caught; add words per language when one is used
    /// A control that buys or pays: its name starts with the order to ("Buy Now", "Pay ₹6,699", "Place your order", "Donate").
    /// Glide never presses one. No question is asked and there is no switch, so a yes cannot buy either; whoever wants that
    /// otherwise changes it here. A tab, or a product's long title that begins with "Buy", is not a purchase, and neither is
    /// a name that only holds the word ("Amazon Pay", "Where to buy", "Continue to payment"). Short text counts: a shop can draw its
    /// Buy Now as plain words, and a click often lands on the words inside the button. A lead-in ("Confirm and pay", "→ Pay now")
    /// and the way the planner describes it ("the Buy Now button") do not hide the order.
    public static func buys(role: String, label: String) -> Bool {
        if ["radiobutton", "tab", "heading"].contains(role) || (role != "button" && label.count > 60) { return false }
        let order = #/(?i)[^\p{L}]*(the )?((confirm|agree|proceed|continue|review|checkout|tap|click|swipe)( and| &| to)? )?(buy|pay|purchase|donate|order now|(make|schedule|authori[sz]e) (a |the )?payment|(place|complete|confirm|submit) (your |the |my )?(order|purchase|payment))\b/#
        return label.trimmingCharacters(in: .whitespaces).prefixMatch(of: order) != nil
    }

    public static func click(role: String, label: String) -> Verdict {
        // choosing a tab or an option sends nothing, and a long link is a title (an article, a product), not a control
        if ["radiobutton", "tab"].contains(role) || (role == "link" && label.count > 60) { return .allow }
        let commit = #/(?i)\b(send|submit|delete|remove|erase|discard|pay|buy|purchase|checkout|post|publish|tweet|transfer|withdraw|donate|confirm|unsubscribe|uninstall|place order|empty trash|sign out|log out)\b/#
        return label.contains(commit) ? .confirm("This looks like it sends, deletes, pays or posts, and may not be undoable.") : .allow
    }

    /// A check that a person is there (a CAPTCHA) is the person's to pass. Glide never tries, whatever the planner asks and whatever is switched off.
    public static func humanCheck(_ label: String) -> Bool {
        label.contains(#/(?i)verify (that )?you('re| are) (a )?human|i('m| am) not a robot|captcha|human verification/#)
    }

    /// In System Settings everything is open to Glide but the Mac's own protections: switching one of those waits for a yes.
    public static func protection(label: String) -> Verdict {
        let guards = #/(?i)\b(firewall|filevault|gatekeeper|lockdown mode|stolen device|remote login|remote management|screen sharing|file sharing|automatic login|find my)\b/#
        return label.contains(guards) ? .confirm("This changes one of the Mac's own protections.") : .allow
    }

    public static func type(text: String, role: String, secure: Bool) -> Verdict {
        if secure { return .deny("Glide never types into password fields.") }
        if text.contains(#/\b\d{6}\b/#) {
            return .confirm("The text has a 6-digit number that could be a one-time code. Real companies never ask you to send one.")
        }
        if text.contains(#/(?i)\b(password|passcode|otp|verification code|security code)\b/#) {
            return .confirm("The text mentions a password or security code.")
        }
        if role == "textarea", text.contains(#/[\w.+-]+@[\w-]+\.[\w.]+/#) {
            return .confirm("The message contains an email address.")
        }
        return .allow
    }

    // shortcut: a single-line chat box is only caught in the apps and sites on Config.returnSends; add an app there when one is missed
    public static func key(chord: String, focusedRole: String?) -> Verdict {
        // judged as the keys that will really be pressed, so "command+delete" and "Meta + Return" count like "cmd+delete"
        guard let (code, flags) = Keys.parse(chord) else { return .allow }  // an unknown chord is never pressed
        let cmd = flags.contains(.maskCommand)
        if code == 36, cmd || focusedRole == "textarea" {
            return .confirm("In a message box this can send the message.")
        }
        if cmd, code == 51 || code == 117 {
            return .confirm("This shortcut can delete things.")
        }
        return .allow
    }

    /// Links open freely only for sites on the trusted list. The person adds to that list when they allow one.
    /// A look-alike such as amazon.net is not amazon.com, so nothing is guessed from the words of the request:
    /// only the site's whole address in those words ("amazon helper demo dot com") counts as the person naming it.
    public static func openURL(_ s: String, trusted: [String], named request: String = "") -> Verdict {
        guard let u = URL(string: s), let scheme = u.scheme?.lowercased(), ["http", "https"].contains(scheme),
              let host = u.host?.lowercased()
        else { return .deny("Glide only opens http and https links.") }
        if trusted.contains(where: { host == $0 || host.hasSuffix("." + $0) }) { return .allow }
        let said = request.lowercased().replacingOccurrences(of: " dot ", with: ".").filter { $0.isLetter || $0.isNumber || $0 == "." || $0 == "-" }
        let site = host.hasPrefix("www.") ? String(host.dropFirst(4)) : host
        if site.contains("."), said.contains(site) { return .allow }
        return .confirm("\(host) is not on your trusted sites. A link taken from the screen can be a trap.")
    }
}
