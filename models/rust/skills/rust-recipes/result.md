# A function that can fail, returning Result with an error, such as when parsing
Use `?` to pass an error up, and `map_err` to turn one kind into another. Never `unwrap`.
```rust
pub fn parse_size(text: &str) -> Result<(u32, u32), String> {
    let (w, h) = text.split_once('x').ok_or("no x in it".to_string())?;
    let w = w.trim().parse::<u32>().map_err(|e| e.to_string())?;
    let h = h.trim().parse::<u32>().map_err(|e| e.to_string())?;
    Ok((w, h))
}
```
