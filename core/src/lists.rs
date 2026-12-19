//! Turns a dictated list into list text, going only by what was said: a spoken
//! heading ("to-do list, call Sam") or markers in order ("first… second…").
//! Anything else comes back untouched. The cues and separators go, and the
//! speaker's other words stay as they were.

use Style::{Bullets, Numbers, ToDos};

#[derive(Clone, Copy, PartialEq)]
enum Style {
    Bullets,
    Numbers,
    ToDos,
}

/// Spoken headings, compared through [`key`] so that spacing, hyphens, case, and
/// Arabic spelling variants don't matter. A plain "list" isn't one: "here is the
/// list. Let me know what you think." is ordinary prose.
const HEADINGS: &[(&str, Style)] = &[
    ("to do list", ToDos),
    ("to dos", ToDos),
    ("task list", ToDos),
    ("checklist", ToDos),
    ("قائمة مهام", ToDos),
    ("مهام", ToDos),
    ("bullet points", Bullets),
    ("bullet list", Bullets),
    ("bulleted list", Bullets),
    ("bullets", Bullets),
    ("shopping list", Bullets),
    ("grocery list", Bullets),
    ("قائمة نقطية", Bullets),
    ("نقاط", Bullets),
    ("numbered list", Numbers),
    ("number list", Numbers),
    ("ordered list", Numbers),
    ("قائمة مرقمة", Numbers),
];
const LONGEST_HEADING_WORDS: usize = 3;

/// Words that may share a sentence with a heading: "here is my to-do list."
const LEAD_IN_WORDS: &[&str] = &[
    "here",
    "heres",
    "is",
    "are",
    "this",
    "these",
    "my",
    "our",
    "the",
    "a",
    "todays",
    "tomorrows",
    "هذه",
    "هذا",
];

/// "Number 2" or "step two". Other words before a number don't mark a list.
const LABELS: &[&str] = &["number", "item", "step", "point", "رقم"];
const COUNTS: &[(&str, usize)] = &[
    ("one", 1),
    ("two", 2),
    ("three", 3),
    ("four", 4),
    ("five", 5),
    ("six", 6),
    ("seven", 7),
    ("eight", 8),
    ("nine", 9),
    ("ten", 10),
    ("واحد", 1),
    ("اثنين", 2),
    ("اثنان", 2),
    ("ثلاثة", 3),
    ("أربعة", 4),
    ("خمسة", 5),
    ("ستة", 6),
    ("سبعة", 7),
    ("ثمانية", 8),
    ("تسعة", 9),
    ("عشرة", 10),
];

/// Ends any run of markers, whatever its length.
const LAST: usize = 0;
const ORDINALS: &[(&str, usize)] = &[
    ("first", 1),
    ("firstly", 1),
    ("second", 2),
    ("secondly", 2),
    ("third", 3),
    ("thirdly", 3),
    ("fourth", 4),
    ("fifth", 5),
    ("sixth", 6),
    ("seventh", 7),
    ("eighth", 8),
    ("ninth", 9),
    ("tenth", 10),
    ("finally", LAST),
    ("lastly", LAST),
    ("أولا", 1),
    ("ثانيا", 2),
    ("ثالثا", 3),
    ("رابعا", 4),
    ("خامسا", 5),
    ("سادسا", 6),
    ("سابعا", 7),
    ("ثامنا", 8),
    ("تاسعا", 9),
    ("عاشرا", 10),
    ("أخيرا", LAST),
];

/// Words that only link items, as in "milk, eggs, and bread".
const JOINERS: &[&str] = &["and", "then", "ثم"];

const SENTENCE_ENDS: &[char] = &['.', ':', '!', '?', '؟'];
const CLAUSE_ENDS: &[char] = &['.', ':', '!', '?', '؟', ',', ';', '،', '؛'];
/// Dropped from the end of an item. A question or exclamation stays one.
const ITEM_ENDS: &[char] = &['.', ':', ',', ';', '،', '؛'];
const LEAD_ENDS: &[char] = &[',', ';', '،', '؛'];

/// Returns `text` as a list if it was dictated as one, and unchanged if not.
/// Each line is its own, so a list said after "new paragraph" still forms.
pub fn format(text: &str) -> String {
    text.split('\n').map(format_line).collect::<Vec<_>>().join("\n")
}

fn format_line(text: &str) -> String {
    let words = words(text);
    let list = headed(&words).or_else(|| marked(&words));
    list.map_or_else(|| text.to_owned(), |list| list.render())
}

struct List<'a> {
    lead: &'a [String],
    style: Style,
    items: Vec<String>,
}

impl List<'_> {
    fn render(&self) -> String {
        let lead = self.lead.join(" ");
        let lead = lead.trim_end_matches(LEAD_ENDS);
        let items = self.items.iter().enumerate().map(|(index, item)| {
            let item = capitalized(item);
            match self.style {
                Bullets => format!("- {item}"),
                Numbers => format!("{}. {item}", index + 1),
                ToDos => format!("- [ ] {item}"),
            }
        });
        let lines: Vec<String> = (!lead.is_empty())
            .then(|| lead.to_owned())
            .into_iter()
            .chain(items)
            .collect();
        lines.join("\n")
    }
}

/// Join detached sentence punctuation ("حليب ، بيض"), leaving operators,
/// command separators and other standalone tokens intact.
pub(crate) fn words(text: &str) -> Vec<String> {
    let mut words: Vec<String> = Vec::new();
    for word in text.split_whitespace() {
        match words.last_mut() {
            Some(last) if word.chars().all(|c| CLAUSE_ENDS.contains(&c) || c == '…') => last.push_str(word),
            _ => words.push(word.to_owned()),
        }
    }
    words
}

/// What a word says, whatever its case, punctuation, or Arabic spelling.
pub(crate) fn key(word: &str) -> String {
    word.chars()
        // Arabic vowel marks count as alphabetic, so they need naming.
        .filter(|c| c.is_alphanumeric() && !('\u{064B}'..='\u{065F}').contains(c))
        .flat_map(char::to_lowercase)
        .map(|c| match c {
            'أ' | 'إ' | 'آ' => 'ا',
            'ة' => 'ه',
            'ى' => 'ي',
            other => other,
        })
        .collect()
}

pub(crate) fn is_one_of(word: &str, words: &[&str]) -> bool {
    let word = key(word);
    words.iter().any(|candidate| key(candidate) == word)
}

/// A list under a spoken heading. The heading must open its sentence, give or
/// take a few lead-in words, and be closed by punctuation, which is what keeps
/// "bullet points are overused" and "we updated the to-do list." as prose.
fn headed(words: &[String]) -> Option<List<'_>> {
    let mut sentence = 0;
    for start in 0..words.len() {
        if start > 0 && words[start - 1].ends_with(SENTENCE_ENDS) {
            sentence = start;
        }
        if !words[sentence..start].iter().all(|word| is_one_of(word, LEAD_IN_WORDS)) {
            continue;
        }
        let mut spoken = String::new();
        for end in start..words.len().min(start + LONGEST_HEADING_WORDS) {
            spoken.push_str(&key(&words[end]));
            if !words[end].ends_with(CLAUSE_ENDS) {
                continue;
            }
            let Some(&(_, style)) = HEADINGS.iter().find(|(heading, _)| key(heading) == spoken) else {
                break;
            };
            // A bare heading is a command and goes. A sentence with the
            // speaker's own words around it is theirs and stays.
            let lead_end = if start == sentence { sentence } else { end + 1 };
            return list_under(&words[..lead_end], style, &words[end + 1..]);
        }
    }
    None
}

fn list_under<'a>(lead: &'a [String], style: Style, body: &[String]) -> Option<List<'a>> {
    let items = match marked(body) {
        Some(list) if list.lead.is_empty() => list.items,
        _ => spoken_items(body),
    };
    // After other text, one item is more likely to be the next sentence.
    let fewest = if lead.is_empty() { 1 } else { 2 };
    (items.len() >= fewest).then_some(List { lead, style, items })
}

/// Separate sentences are the items if there are several, so an item can hold
/// commas. Otherwise the commas separate them.
fn spoken_items(words: &[String]) -> Vec<String> {
    let mut pieces: Vec<&[String]> = words.split_inclusive(|word| word.ends_with(SENTENCE_ENDS)).collect();
    if pieces.len() < 2 {
        pieces = words.split_inclusive(|word| word.ends_with(CLAUSE_ENDS)).collect();
    }
    pieces
        .into_iter()
        .map(item_text)
        .filter(|item| !item.is_empty())
        .collect()
}

fn item_text(mut words: &[String]) -> String {
    while let [first, rest @ ..] = words
        && is_one_of(first, JOINERS)
    {
        words = rest;
    }
    while let [rest @ .., last] = words
        && is_one_of(last, JOINERS)
    {
        words = rest;
    }
    words.join(" ").trim_end_matches(ITEM_ENDS).to_owned()
}

struct Marker {
    /// The label, or empty for ordinals; a list doesn't mix them.
    family: String,
    value: usize,
    words: usize,
}

/// A numbered list from at least two markers in order, starting at the first.
fn marked(words: &[String]) -> Option<List<'_>> {
    (0..words.len()).find_map(|first| {
        let head = marker_at(words, first).filter(|marker| marker.value == 1)?;
        let mut found = vec![(first, head.words)];
        for index in first + head.words..words.len() {
            match marker_at(words, index) {
                Some(next) if next.value == LAST && found.len() >= 2 => {
                    found.push((index, next.words));
                    break;
                }
                Some(next) if next.family == head.family && next.value == found.len() + 1 => {
                    found.push((index, next.words));
                }
                _ => {}
            }
        }
        if found.len() < 2 {
            return None;
        }
        let ends = found[1..].iter().map(|&(index, _)| index).chain([words.len()]);
        let items: Vec<String> = found
            .iter()
            .zip(ends)
            .map(|(&(index, length), end)| item_text(&words[index + length..end]))
            .collect();
        items.iter().all(|item| !item.is_empty()).then_some(List {
            lead: &words[..first],
            style: Numbers,
            items,
        })
    })
}

fn marker_at(words: &[String], index: usize) -> Option<Marker> {
    let word = key(&words[index]);
    if let Some(&(_, value)) = ORDINALS.iter().find(|(ordinal, _)| key(ordinal) == word) {
        if !opens_clause(words, index) {
            return None;
        }
        let of_all = words
            .get(index + 1..index + 3)
            .is_some_and(|next| key(&next[0]) == "of" && key(&next[1]) == "all");
        return Some(Marker {
            family: String::new(),
            value,
            words: if of_all { 3 } else { 1 },
        });
    }
    if !is_one_of(&word, LABELS) {
        return None;
    }
    let value = count(words.get(index + 1)?)?;
    // Whisper can drop the punctuation here, but still capitalizes: "Number 1,
    // Eggs Number 2, Milk". Lowercase mid-sentence is prose: "room number 2".
    let capitalized = words[index].chars().next().is_some_and(char::is_uppercase);
    (capitalized || opens_clause(words, index)).then_some(Marker {
        family: word,
        value,
        words: 2,
    })
}

fn count(word: &str) -> Option<usize> {
    let word = key(word);
    let number = word.parse().ok().filter(|number| *number != LAST);
    number.or_else(|| {
        COUNTS
            .iter()
            .find(|(spoken, _)| key(spoken) == word)
            .map(|&(_, value)| value)
    })
}

/// True at the start of a clause, including after a joiner: "…, and second, …".
fn opens_clause(words: &[String], index: usize) -> bool {
    let closed = |index: usize| index == 0 || words[index - 1].ends_with(CLAUSE_ENDS);
    closed(index) || (is_one_of(&words[index - 1], JOINERS) && closed(index - 1))
}

/// Leaves words like "iPhone" alone.
fn capitalized(item: &str) -> String {
    let mut chars = item.chars();
    match (chars.next(), chars.next()) {
        (Some(first), second) if !second.is_some_and(char::is_uppercase) => {
            first.to_uppercase().chain(item[first.len_utf8()..].chars()).collect()
        }
        _ => item.to_owned(),
    }
}

#[cfg(test)]
mod tests {
    use super::format;

    fn assert_each(cases: &[(&str, &str)]) {
        for (spoken, expected) in cases {
            assert_eq!(&format(spoken), expected, "for: {spoken}");
        }
    }

    fn assert_unchanged(cases: &[&str]) {
        for text in cases {
            assert_eq!(&format(text), text);
        }
    }

    /// These inputs are what Parakeet, Whisper, and Cohere wrote for spoken lists.
    #[test]
    fn a_heading_styles_the_items_after_it() {
        assert_each(&[
            (
                "to-do list. Call Sarah. Send the report. Book the flights.",
                "- [ ] Call Sarah\n- [ ] Send the report\n- [ ] Book the flights",
            ),
            (
                "to-do list, call Sarah, send the report, book the flights.",
                "- [ ] Call Sarah\n- [ ] Send the report\n- [ ] Book the flights",
            ),
            ("Bullet points, milk, eggs, bread,", "- Milk\n- Eggs\n- Bread"),
            (
                "Numbered list. Wake up early, go for a run, make breakfast.",
                "1. Wake up early\n2. Go for a run\n3. Make breakfast",
            ),
            ("Shopping list, milk, eggs, and bread.", "- Milk\n- Eggs\n- Bread"),
            (
                "Checklist. Pack the charger. Pack the passport. Lock the door.",
                "- [ ] Pack the charger\n- [ ] Pack the passport\n- [ ] Lock the door",
            ),
        ]);
    }

    #[test]
    fn markers_in_order_make_a_numbered_list() {
        assert_each(&[
            (
                "Number 1, eggs. Number 2, milk. Number 3, bread.",
                "1. Eggs\n2. Milk\n3. Bread",
            ),
            ("Number 1 eggs. Number 2 milk.", "1. Eggs\n2. Milk"),
            (
                "Number 1 eggs Number 2 milk Number 3 bread",
                "1. Eggs\n2. Milk\n3. Bread",
            ),
            ("Number 1, Eggs Number 2, Milk", "1. Eggs\n2. Milk"),
            (
                "First, call Sarah. Second, send the report. Third, book the flights.",
                "1. Call Sarah\n2. Send the report\n3. Book the flights",
            ),
            (
                "First call Sarah, second send the report, and finally book the flights.",
                "1. Call Sarah\n2. Send the report\n3. Book the flights",
            ),
            ("First of all, thanks. Second of all, sorry.", "1. Thanks\n2. Sorry"),
            (
                "Step 1. Mix the flour. Step 2. Add the eggs. Step 3. Bake for 10 minutes.",
                "1. Mix the flour\n2. Add the eggs\n3. Bake for 10 minutes",
            ),
            ("Step one, mix. Step two, bake.", "1. Mix\n2. Bake"),
        ]);
    }

    #[test]
    fn a_heading_and_markers_together_use_the_heading_style() {
        assert_each(&[(
            "To-do list. First, call Sarah, Sam, and Lee. Second, book the flights.",
            "- [ ] Call Sarah, Sam, and Lee\n- [ ] Book the flights",
        )]);
    }

    #[test]
    fn the_speakers_own_words_stay_above_the_list() {
        assert_each(&[
            (
                "Here is my to-do list. Call Sarah. Send the report.",
                "Here is my to-do list.\n- [ ] Call Sarah\n- [ ] Send the report",
            ),
            (
                "Today's checklist: pack the charger, lock the door.",
                "Today's checklist:\n- [ ] Pack the charger\n- [ ] Lock the door",
            ),
            (
                "Thanks for the update. Bullet points, milk, eggs.",
                "Thanks for the update.\n- Milk\n- Eggs",
            ),
            (
                "The plan is simple, number 1, eggs, number 2, milk.",
                "The plan is simple\n1. Eggs\n2. Milk",
            ),
        ]);
    }

    #[test]
    fn items_keep_their_inner_words_and_marks() {
        assert_each(&[
            (
                "Bullet points. Call Sarah, Sam, and Lee. Pay $1,200 by 3.30.",
                "- Call Sarah, Sam, and Lee\n- Pay $1,200 by 3.30",
            ),
            (
                "To-do list. Is the room free? Ask Sam!",
                "- [ ] Is the room free?\n- [ ] Ask Sam!",
            ),
            ("Bullet points, iPhone, eBay.", "- iPhone\n- eBay"),
        ]);
    }

    #[test]
    fn arabic_models_output_works_too() {
        assert_each(&[
            (
                "قائمة مهام. اتصل بسارة. أرسل التقرير. أحجز الرحلة.",
                "- [ ] اتصل بسارة\n- [ ] أرسل التقرير\n- [ ] أحجز الرحلة",
            ),
            ("نقاط ، حليب ، بيض ، خبز", "- حليب\n- بيض\n- خبز"),
            (
                "قائمة مرقمة. استيقظ مبكرا. أذهب للجري. حضر الفطور.",
                "1. استيقظ مبكرا\n2. أذهب للجري\n3. حضر الفطور",
            ),
            (
                "أولاً ، اتصل بسارة. ثانيًا ، أرسل التقرير. ثالثًا ، أحجز الرحلة.",
                "1. اتصل بسارة\n2. أرسل التقرير\n3. أحجز الرحلة",
            ),
            (
                "رقم واحد: بيض، رقم اثنين: حليب، رقم ثلاثة: خبز",
                "1. بيض\n2. حليب\n3. خبز",
            ),
        ]);
    }

    #[test]
    fn each_line_is_formatted_on_its_own() {
        assert_each(&[(
            "Hi Sam,\n\nShopping list, milk, bread.\nThanks.",
            "Hi Sam,\n\n- Milk\n- Bread\nThanks.",
        )]);
    }

    #[test]
    fn ordinary_sentences_are_left_alone() {
        assert_unchanged(&[
            "",
            "Bullet points are not always the best way to explain an idea.",
            "First, I went home, and then I went to bed.",
            "We updated the to-do list. Call me when you can.",
            "Here is the checklist. Let me know what you think.",
            "Thanks for the update. Bullet points, please.",
            "Room number 1 is big and room number 2 is small.",
            "First Avenue and Second Avenue are closed.",
            "Hold on a second, first I need coffee.",
            "To-do list.",
            "Second, third, and fourth place all went home.",
        ]);
    }

    #[test]
    fn markers_out_of_order_are_not_a_list() {
        assert_unchanged(&[
            "Number 2, milk. Number 1, eggs.",
            "Number 1, eggs. Step 2, milk.",
            "Finally, first, we left.",
        ]);
    }

    #[test]
    fn a_marker_with_nothing_after_it_is_not_a_list() {
        assert_unchanged(&["Number 1. Number 2."]);
    }
}
