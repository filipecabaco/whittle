# Counting or grouping with a HashMap or BTreeMap
`entry` gets what's there or puts something in. A BTreeMap keeps its keys in order, and a HashMap doesn't. Sort a HashMap's entries before giving them as a list.
```rust
use std::collections::{BTreeMap, HashMap};

pub fn count(letters: &str) -> HashMap<char, usize> {
    let mut counts = HashMap::new();
    for c in letters.chars() {
        *counts.entry(c).or_insert(0) += 1;
    }
    counts
}

pub fn by_first(words: &[&str]) -> BTreeMap<char, Vec<String>> {
    let mut groups: BTreeMap<char, Vec<String>> = BTreeMap::new();
    for word in words {
        if let Some(c) = word.chars().next() {
            groups.entry(c).or_default().push(word.to_string());
        }
    }
    for group in groups.values_mut() {
        group.sort();
    }
    groups
}

pub fn most_first(counts: HashMap<String, usize>) -> Vec<(String, usize)> {
    let mut list: Vec<(String, usize)> = counts.into_iter().collect();
    list.sort_by(|a, b| b.1.cmp(&a.1).then(a.0.cmp(&b.0)));
    list
}
```
