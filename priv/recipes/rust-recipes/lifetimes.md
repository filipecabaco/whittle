# Returning a &str or other reference to what was passed in, with a lifetime 'a
What's returned borrows from what came in, so both have `'a`. Nothing made inside the function can be returned this way: return a String instead.
```rust
pub fn first_word<'a>(text: &'a str) -> Option<&'a str> {
    text.split_whitespace().next()
}

pub fn shortest<'a>(words: &[&'a str]) -> Option<&'a str> {
    words.iter().copied().min_by_key(|word| word.len())
}

pub struct Reader<'a> {
    rest: &'a str,
}

impl<'a> Reader<'a> {
    pub fn new(text: &'a str) -> Self {
        Reader { rest: text }
    }

    pub fn take(&mut self, n: usize) -> &'a str {
        let (now, later) = self.rest.split_at(n.min(self.rest.len()));
        self.rest = later;
        now
    }
}
```
