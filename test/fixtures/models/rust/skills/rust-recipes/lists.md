# Lists: filtering, sorting, and going through a Vec keeping something as you go
Start with an empty Vec, and look at the last thing kept with `last_mut`. Sort first if the order isn't known. `filter` gets a reference to each item.
```rust
pub fn even_squares(numbers: &[i32]) -> Vec<i32> {
    numbers.iter().filter(|&&n| n % 2 == 0).map(|&n| n * n).collect()
}

pub fn runs(letters: &[char]) -> Vec<(char, usize)> {
    let mut out: Vec<(char, usize)> = Vec::new();
    for &c in letters {
        match out.last_mut() {
            Some((last, n)) if *last == c => *n += 1,
            _ => out.push((c, 1)),
        }
    }
    out
}

pub fn unique(mut words: Vec<String>) -> Vec<String> {
    words.sort();
    words.dedup();
    words
}

pub fn nearby(numbers: &[i32]) -> Vec<i32> {
    numbers.windows(2).map(|w| w[1] - w[0]).collect()
}
```
