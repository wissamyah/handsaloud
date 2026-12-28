import Foundation

/// What people say to begin and end teaching a task.
public enum TeachingPhrase {
    /// The name of the task to learn, which is empty for "watch me". Nil when this is about something else.
    public static func start(_ speech: String) -> String? {
        let text = Phrase.normalize(speech)
        if ["watch me", "watch this", "watch what i do", "learn a task", "learn a new task", "learn this", "let me teach you something", "let me teach you a task"].contains(text) { return "" }
        let patterns = [
            #/learn (?:a|this|a new) (?:task|routine) (?:called |named )?(.+)/#, #/(?:let me|i will|i'll|i want to) teach you (?:a (?:new )?task (?:called |named )?|how to |to )?(.+)/#,
            #/watch how i (?:do )?(.+)/#, #/learn how to (.+)/#,
        ]
        for pattern in patterns {
            guard let match = text.wholeMatch(of: pattern) else { continue }
            var name = String(match.1)
            for lead in ["my ", "the "] where name.hasPrefix(lead) { name.removeFirst(lead.count) }
            return tidy(name)
        }
        return nil
    }

    public static func isDone(_ speech: String) -> Bool {
        ["done", "i'm done", "i am done", "all done", "finished", "i'm finished", "that's it", "that is it", "that's all", "stop", "stop watching", "stop recording", "save it", "save"].contains(Phrase.normalize(speech))
    }

    public static func isCancel(_ speech: String) -> Bool { ["cancel", "never mind", "nevermind", "forget it", "don't save it"].contains(Phrase.normalize(speech)) }

    /// "weekly report" becomes "Weekly report", without anything a name does not need.
    public static func tidy(_ name: String) -> String {
        let clean = ScreenState.clean(name, 60).trimmingCharacters(in: .whitespaces)
        return clean.prefix(1).uppercased() + clean.dropFirst()
    }
}
