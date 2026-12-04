//! The read boundary.
//!
//! `std::fs` reads are allowed only in this module. Callers use [`read_text`].

use std::fs::File;
use std::io::{self, ErrorKind, Read};
use std::path::{Path, PathBuf};

/// Byte limit passed to the reader. It fits in `u32` and in `usize`.
const TEXT_LIMIT: u32 = 65_536;

/// Largest file [`read_text`] will load, in bytes.
pub const MAX_TEXT_BYTES: u64 = 65_536;

/// Why a read failed.
#[derive(Clone, Debug, Eq, PartialEq)]
pub enum ReadCause {
    /// The path does not exist.
    Missing,
    /// The path is a directory.
    Directory,
    /// The process may not read the path.
    PermissionDenied,
    /// The bytes are not UTF-8.
    ///
    /// `valid_up_to` is the index of the first invalid byte.
    InvalidUtf8 {
        /// Number of leading bytes that are valid UTF-8.
        valid_up_to: usize,
    },
    /// The file is longer than [`MAX_TEXT_BYTES`].
    TooLarge {
        /// The limit that was exceeded, in bytes.
        limit: u64,
    },
    /// The path walks a symbolic-link cycle.
    SymlinkLoop,
    /// An I/O failure other than the causes above.
    ///
    /// `kind` is the `Debug` name of the `std::io::ErrorKind`. `detail` is the
    /// error's own message.
    Other {
        /// `Debug` spelling of the I/O error kind.
        kind: String,
        /// Message from the underlying error.
        detail: String,
    },
}

/// A failed read. The path and the cause are both part of the fault.
#[derive(Clone, Debug, Eq, PartialEq)]
pub struct ReadFault {
    path: PathBuf,
    cause: ReadCause,
}

impl ReadFault {
    /// Path that could not be read.
    #[must_use]
    pub fn path(&self) -> &Path {
        self.path.as_path()
    }

    /// Why the read failed.
    #[must_use]
    pub const fn cause(&self) -> &ReadCause {
        &self.cause
    }
}

impl std::fmt::Display for ReadFault {
    fn fmt(&self, formatter: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        write!(
            formatter,
            "cannot read {}: {}",
            self.path.display(),
            cause_text(&self.cause)
        )
    }
}

impl std::error::Error for ReadFault {}

impl std::fmt::Display for ReadCause {
    fn fmt(&self, formatter: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        formatter.write_str(&cause_text(self))
    }
}

/// Read `path` as UTF-8, refusing a file longer than [`MAX_TEXT_BYTES`].
///
/// # Errors
///
/// Returns a [`ReadFault`] naming `path` when the path is missing, a directory,
/// not permitted, a symbolic-link loop, not valid UTF-8, larger than the limit,
/// or fails for another I/O reason.
pub fn read_text(path: &Path) -> Result<String, ReadFault> {
    let file = match open_for_read(path) {
        Ok(file) => file,
        Err(error) => return Err(fault(path, classify(&error))),
    };
    let bytes = match read_at_most(file, TEXT_LIMIT) {
        Ok(bytes) => bytes,
        Err(BoundError::TooLarge { limit }) => {
            return Err(fault(path, ReadCause::TooLarge { limit }));
        }
        Err(BoundError::Io(error)) => return Err(fault(path, classify(&error))),
    };
    match String::from_utf8(bytes) {
        Ok(text) => Ok(text),
        Err(error) => Err(fault(
            path,
            ReadCause::InvalidUtf8 {
                valid_up_to: error.utf8_error().valid_up_to(),
            },
        )),
    }
}

#[expect(
    clippy::disallowed_methods,
    reason = "this module is the read boundary"
)]
fn open_for_read(path: &Path) -> io::Result<File> {
    File::open(path)
}

fn fault(path: &Path, cause: ReadCause) -> ReadFault {
    ReadFault {
        path: path.to_path_buf(),
        cause,
    }
}

fn classify(error: &io::Error) -> ReadCause {
    if is_symlink_loop(error) {
        return ReadCause::SymlinkLoop;
    }
    match error.kind() {
        ErrorKind::NotFound => ReadCause::Missing,
        ErrorKind::IsADirectory => ReadCause::Directory,
        ErrorKind::PermissionDenied => ReadCause::PermissionDenied,
        kind => ReadCause::Other {
            kind: format!("{kind:?}"),
            detail: error.to_string(),
        },
    }
}

fn is_symlink_loop(error: &io::Error) -> bool {
    #[cfg(unix)]
    {
        error.raw_os_error() == Some(libc::ELOOP)
    }
    #[cfg(not(unix))]
    {
        let _ = error;
        false
    }
}

#[derive(Debug)]
enum BoundError {
    TooLarge { limit: u64 },
    Io(io::Error),
}

fn read_at_most(mut reader: impl Read, limit: u32) -> Result<Vec<u8>, BoundError> {
    let limit_usize = usize_limit(limit);
    let mut body = Vec::new();
    let mut chunk = [0_u8; 8_192];
    loop {
        let read = reader.read(&mut chunk).map_err(BoundError::Io)?;
        if read == 0 {
            return Ok(body);
        }
        let next = body.len() + read;
        if next > limit_usize {
            return Err(BoundError::TooLarge {
                limit: u64::from(limit),
            });
        }
        body.extend_from_slice(&chunk[..read]);
    }
}

fn usize_limit(limit: u32) -> usize {
    // 65536 fits in `usize` on every host this crate's gate runs on.
    limit as usize
}

fn cause_text(cause: &ReadCause) -> String {
    match cause {
        ReadCause::Missing => "no such file".to_owned(),
        ReadCause::Directory => "is a directory".to_owned(),
        ReadCause::PermissionDenied => "permission denied".to_owned(),
        ReadCause::InvalidUtf8 { valid_up_to } => {
            format!("is not valid UTF-8, valid up to byte {valid_up_to}")
        }
        ReadCause::TooLarge { limit } => format!("is larger than {limit} bytes"),
        ReadCause::SymlinkLoop => "is a symbolic-link loop".to_owned(),
        ReadCause::Other { kind, detail } => format!("{kind}: {detail}"),
    }
}

#[cfg(test)]
mod tests {
    use std::io::{self, ErrorKind, Read};

    use super::{BoundError, ReadCause, TEXT_LIMIT, classify, read_at_most};

    #[test]
    fn the_public_limit_is_the_reader_limit() {
        assert_eq!(u64::from(TEXT_LIMIT), super::MAX_TEXT_BYTES);
    }

    #[test]
    fn not_found_is_missing() {
        let error = io::Error::new(ErrorKind::NotFound, "gone");
        assert_eq!(classify(&error), ReadCause::Missing);
    }

    #[test]
    fn a_directory_kind_is_a_directory() {
        let error = io::Error::new(ErrorKind::IsADirectory, "dir");
        assert_eq!(classify(&error), ReadCause::Directory);
    }

    #[test]
    fn permission_denied_is_permission_denied() {
        let error = io::Error::new(ErrorKind::PermissionDenied, "no");
        assert_eq!(classify(&error), ReadCause::PermissionDenied);
    }

    #[cfg(unix)]
    #[test]
    fn a_raw_eloop_is_a_symlink_loop() {
        let error = io::Error::from_raw_os_error(libc::ELOOP);
        assert_eq!(classify(&error), ReadCause::SymlinkLoop);
    }

    #[cfg(not(unix))]
    #[test]
    fn a_non_unix_host_has_no_symlink_loop_kind() {
        let error = io::Error::new(ErrorKind::Other, "loop");
        assert!(!super::is_symlink_loop(&error));
    }

    #[test]
    fn another_kind_keeps_its_name_and_message() {
        let error = io::Error::new(ErrorKind::AlreadyExists, "present");
        match classify(&error) {
            ReadCause::Other { kind, detail } => {
                assert_eq!(kind, format!("{:?}", ErrorKind::AlreadyExists));
                assert!(detail.contains("present"), "{detail}");
            }
            other => panic!("expected another kind, got {other:?}"),
        }
    }

    #[test]
    fn an_empty_reader_yields_no_bytes() {
        let mut reader = io::Cursor::new(Vec::<u8>::new());
        let body = read_at_most(&mut reader, TEXT_LIMIT).expect("empty read");
        assert_eq!(body, b"");
    }

    #[test]
    fn a_short_reader_is_returned_whole() {
        let mut reader = ShortReader {
            data: b"abcde",
            pos: 0,
        };
        let body = read_at_most(&mut reader, TEXT_LIMIT).expect("short read");
        assert_eq!(body, b"abcde");
    }

    #[test]
    fn a_reader_at_the_limit_is_returned_whole() {
        let data = vec![b'x'; 4];
        let mut reader = io::Cursor::new(data.clone());
        let body = read_at_most(&mut reader, 4).expect("exact limit");
        assert_eq!(body, data);
    }

    #[test]
    fn a_reader_past_the_limit_is_too_large() {
        let mut reader = io::Cursor::new(vec![b'x'; 5]);
        let error = read_at_most(&mut reader, 4).expect_err("over the limit");
        assert!(matches!(error, BoundError::TooLarge { limit: 4 }));
    }

    #[test]
    fn a_reader_error_is_returned() {
        let mut reader = FailingReader;
        let error = read_at_most(&mut reader, TEXT_LIMIT).expect_err("read fails");
        match error {
            BoundError::Io(io_error) => {
                assert_eq!(io_error.kind(), ErrorKind::BrokenPipe);
            }
            BoundError::TooLarge { .. } => panic!("expected an I/O error"),
        }
    }

    /// Returns at most two bytes at a time, so the loop runs more than once.
    struct ShortReader {
        data: &'static [u8],
        pos: usize,
    }

    impl Read for ShortReader {
        fn read(&mut self, buf: &mut [u8]) -> io::Result<usize> {
            let rest = self.data.len().saturating_sub(self.pos);
            let count = rest.min(buf.len()).min(2);
            buf[..count].copy_from_slice(&self.data[self.pos..self.pos + count]);
            self.pos += count;
            Ok(count)
        }
    }

    struct FailingReader;

    impl Read for FailingReader {
        fn read(&mut self, _buf: &mut [u8]) -> io::Result<usize> {
            Err(io::Error::new(ErrorKind::BrokenPipe, "closed"))
        }
    }
}
