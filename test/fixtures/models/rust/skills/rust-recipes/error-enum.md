# An error enum of your own, with Display and std::error::Error
```rust
use std::fmt;

#[derive(Debug, Clone, PartialEq)]
pub enum LoadError {
    Missing,
    Bad(String),
}

impl fmt::Display for LoadError {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        match self {
            LoadError::Missing => write!(f, "it is missing"),
            LoadError::Bad(what) => write!(f, "bad value: {what}"),
        }
    }
}

impl std::error::Error for LoadError {}

pub fn load(text: &str) -> Result<i32, LoadError> {
    if text.is_empty() {
        return Err(LoadError::Missing);
    }
    text.parse().map_err(|_| LoadError::Bad(text.to_string()))
}
```
