# A grid, matrix or table, as a Vec of Vecs
Indexes are `usize`, which can't go below zero, so check before subtracting.
```rust
pub fn flip(grid: &[Vec<i32>]) -> Vec<Vec<i32>> {
    let rows = grid.len();
    let columns = grid.first().map_or(0, |row| row.len());
    (0..columns).map(|c| (0..rows).map(|r| grid[r][c]).collect()).collect()
}

pub fn beside(grid: &[Vec<u8>], r: usize, c: usize) -> usize {
    let mut found = 0;
    for dr in -1i32..=1 {
        for dc in -1i32..=1 {
            let (y, x) = (r as i32 + dr, c as i32 + dc);
            let inside = y >= 0 && x >= 0 && (y as usize) < grid.len() && (x as usize) < grid[0].len();
            if (dr, dc) != (0, 0) && inside && grid[y as usize][x as usize] == 1 {
                found += 1;
            }
        }
    }
    found
}
```
