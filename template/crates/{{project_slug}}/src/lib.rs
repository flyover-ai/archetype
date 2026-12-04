//! Typed reads of UTF-8 files.
//!
//! [`read_text`] is the only file read this crate exposes. Every I/O and
//! decoding failure becomes a [`ReadFault`] that names the path and the cause.

mod boundary;

pub use boundary::{MAX_TEXT_BYTES, ReadCause, ReadFault, read_text};
