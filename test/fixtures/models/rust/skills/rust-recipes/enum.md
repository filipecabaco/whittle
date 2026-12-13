# An enum whose kinds hold values, and a match on it
Every kind needs an arm in the match.
```rust
#[derive(Debug, Clone, PartialEq)]
pub enum Event {
    Key(char),
    Move { x: i32, y: i32 },
    Quit,
}

impl Event {
    pub fn describe(&self) -> String {
        match self {
            Event::Key(c) => format!("key {c}"),
            Event::Move { x, y } => format!("move {x},{y}"),
            Event::Quit => "quit".to_string(),
        }
    }
}
```
