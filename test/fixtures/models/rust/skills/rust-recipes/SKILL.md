---
name: rust-recipes
description: Small working Rust patterns to copy, for a small model.
---
Each file is one pattern. Whittle gives a model the one that suits.

- [A queue, or a cache that drops the oldest or least recently used](cache.md)
- [Turning one type into another, with From, FromStr or TryFrom](convert.md)
- [An enum whose kinds hold values, and a match on it](enum.md)
- [An error enum of your own, with Display and std::error::Error](error-enum.md)
- [Taking a function or closure, or returning one](functions.md)
- [A generic struct or function, for any type T](generic.md)
- [A grid, matrix or table, as a Vec of Vecs](grid.md)
- [Counting or grouping with a HashMap or BTreeMap](hashmap.md)
- [An iterator of your own, with Iterator and next](iterator.md)
- [Returning a &str or other reference to what was passed in, with a lifetime 'a](lifetimes.md)
- [A linked list, or other nodes that own the next one, with Option<Box<Node>>](linked.md)
- [Lists: filtering, sorting, and going through a Vec keeping something as you go](lists.md)
- [Operators such as + and ==, and ordering, for your own type](operators.md)
- [A function that can fail, returning Result with an error, such as when parsing](result.md)
- [Something shared by many threads and cloned, with Arc and Mutex](shared.md)
- [Working something out with a stack, such as brackets that must match or a calculator](stack.md)
- [Text: changing letters, characters and words of a string](strings.md)
- [A struct with new and methods that change it](struct.md)
- [Work split among threads](threads.md)
- [A trait, structs that implement it, and a list of Box<dyn Trait>](trait.md)
- [A binary tree, with insert, contains and going through it in order](tree.md)
