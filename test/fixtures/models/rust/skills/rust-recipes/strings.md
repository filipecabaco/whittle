# Text: changing letters, characters and words of a string
A `&str` can't be indexed by number. Go through `chars()`, and collect into a String. For letters of the alphabet, work with `u8`.
```rust
pub fn shout(text: &str) -> String {
    text.split_whitespace()
        .map(|word| word.to_uppercase())
        .collect::<Vec<String>>()
        .join(" ")
}

pub fn capital(word: &str) -> String {
    let mut chars = word.chars();
    match chars.next() {
        Some(first) => first.to_uppercase().collect::<String>() + chars.as_str(),
        None => String::new(),
    }
}

pub fn mirror(c: char) -> char {
    match c {
        'a'..='z' => (b'a' + (b'z' - c as u8)) as char,
        'A'..='Z' => (b'A' + (b'Z' - c as u8)) as char,
        _ => c,
    }
}
```
