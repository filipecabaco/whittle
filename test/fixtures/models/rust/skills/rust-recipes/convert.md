# Turning one type into another, with From, FromStr or TryFrom
Write `From`, and `.into()` comes with it. Use `FromStr` for `.parse()`, and `TryFrom` for what can fail.
```rust
use std::str::FromStr;

#[derive(Debug, Clone, Copy, PartialEq)]
pub struct Metres(pub f64);
#[derive(Debug, Clone, Copy, PartialEq)]
pub struct Feet(pub f64);

impl From<Feet> for Metres {
    fn from(feet: Feet) -> Self {
        Metres(feet.0 * 0.3048)
    }
}

impl FromStr for Metres {
    type Err = String;

    fn from_str(text: &str) -> Result<Self, Self::Err> {
        text.trim_end_matches('m').trim().parse().map(Metres).map_err(|_| format!("bad length: {text}"))
    }
}

impl TryFrom<f64> for Metres {
    type Error = String;

    fn try_from(n: f64) -> Result<Self, Self::Error> {
        if n < 0.0 { Err("below zero".to_string()) } else { Ok(Metres(n)) }
    }
}
```
