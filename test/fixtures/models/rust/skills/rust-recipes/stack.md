# Working something out with a stack, such as brackets that must match or a calculator
```rust
pub fn closed(text: &str) -> bool {
    let mut open = Vec::new();
    for c in text.chars() {
        match c {
            '<' => open.push('>'),
            '>' => {
                if open.pop() != Some(c) {
                    return false;
                }
            }
            _ => {}
        }
    }
    open.is_empty()
}

pub fn sums(text: &str) -> Option<i64> {
    let mut stack: Vec<i64> = Vec::new();
    for word in text.split_whitespace() {
        match word {
            "plus" => {
                let b = stack.pop()?;
                let a = stack.pop()?;
                stack.push(a + b);
            }
            _ => stack.push(word.parse().ok()?),
        }
    }
    if stack.len() == 1 { stack.pop() } else { None }
}
```
