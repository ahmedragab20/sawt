//! What was learned from the user has the last word, but only where it was meant.

use std::path::{Path, PathBuf};
use std::sync::{Mutex, MutexGuard, PoisonError};

use sawt_core::editor::{Editor, Place};
use sawt_core::learn::Rules;

/// An empty data folder, for one test at a time.
struct Home(PathBuf, #[expect(dead_code)] MutexGuard<'static, ()>);

impl Home {
    fn new() -> Self {
        static ONE_AT_A_TIME: Mutex<()> = Mutex::new(());
        let turn = ONE_AT_A_TIME.lock().unwrap_or_else(PoisonError::into_inner);
        let home = std::env::temp_dir().join(format!("sawt-learned-{}", std::process::id()));
        // SAFETY: the tests here take turns, and nothing else runs in this process.
        unsafe { std::env::set_var("SAWT_HOME", &home) };
        Self(home, turn)
    }
}

impl Drop for Home {
    fn drop(&mut self) {
        let _ = std::fs::remove_dir_all(&self.0);
    }
}

#[test]
fn a_fix_counts_from_the_moment_it_is_learned() {
    let _home = Home::new();
    let mut rules = Rules::open_default().unwrap();
    let mut editor = Editor::default();
    let mut say = || editor.edit("Open salt.", None, &Place::default()).unwrap();

    rules.record("salt", "sawt", None, false).unwrap();
    assert_eq!(say(), "Open salt.");
    rules.record("salt", "sawt", None, false).unwrap();
    assert_eq!(say(), "Open sawt.");
    rules.remove("salt", "sawt").unwrap();
    assert_eq!(say(), "Open salt.");
}

#[test]
#[ignore = "needs models/thinker.gguf"]
fn a_fix_from_one_app_changes_another_only_where_its_name_is_on_screen() {
    let _home = Home::new();
    let mut rules = Rules::open_default().unwrap();
    for (heard, meant) in [("will", "Will"), ("its", "It's"), ("salt", "sawt")] {
        for _ in 0..2 {
            rules.record(heard, meant, Some("messages"), true).unwrap();
        }
    }
    let model = Path::new(env!("CARGO_MANIFEST_DIR")).join("../models/thinker.gguf");
    let mut editor = Editor::open(&model).unwrap();
    let mut say = |heard: &str, app: &str, screen: &str| {
        let place = Place {
            app: Some(app.to_owned()),
            screen: screen.to_owned(),
            ..Place::default()
        };
        editor.edit(heard, None, &place).unwrap()
    };
    for (heard, screen) in [
        ("I will be there at nine.", "We will talk. Will you come?"),
        ("The company changed its name last year.", "It's a long story."),
        ("Pass me the salt, please.", "Pepper"),
    ] {
        assert_eq!(say(heard, "mail", screen), heard);
    }
    assert_eq!(say("Open salt.", "messages", ""), "Open sawt.");
    assert_eq!(say("Open salt.", "mail", "~/Projects/sawt"), "Open sawt.");
}
