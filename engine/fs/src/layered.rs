//! a game's RomFS with some of its files replaced by files on the host, the
//! way Luma's LayeredFS and Citra's mods folder do it: a translation or a
//! mod is a folder of files named as the game's own are.
//!
//! a game reads its RomFS as one image and finds its files in the image's
//! tables itself, so the files are replaced in the tables: a replaced file's
//! entry points past the end of the image, where the host's file is, and
//! everything else stays byte for byte where it was. only files the game
//! already has can be replaced, a file it does not have is left out.

use std::path::{Path, PathBuf};

use memmap2::Mmap;

use crate::RomFs;

/// what file data is aligned to, as the image's own is.
const ALIGN: u64 = 16;

pub struct Layered {
    /// the image's header and tables, the replaced files' entries changed.
    tables: Vec<u8>,
    /// how long the image was, where the replacements start.
    original: u64,
    /// the replacements, each where it starts in the image as the game
    /// reads it, in that order.
    files: Vec<(u64, Mmap)>,
    size: u64,
    /// how many files were replaced, and how many of the folders' files the
    /// game has none for.
    pub replaced: usize,
    pub unknown: Vec<String>,
}

impl std::fmt::Debug for Layered {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        write!(f, "Layered({} files replaced, {} bytes)", self.replaced, self.size)
    }
}

/// every file under dir, as (path from dir with forward slashes, file).
fn files_under(dir: &Path) -> Vec<(String, PathBuf)> {
    let mut found = Vec::new();
    let mut pending = vec![(String::new(), dir.to_path_buf())];
    while let Some((prefix, dir)) = pending.pop() {
        let Ok(entries) = std::fs::read_dir(&dir) else { continue };
        for entry in entries.flatten() {
            let name = entry.file_name().to_string_lossy().into_owned();
            let path = entry.path();
            let inside = if prefix.is_empty() { name } else { format!("{prefix}/{name}") };
            if path.is_dir() {
                pending.push((inside, path));
            } else if path.is_file() {
                found.push((inside, path));
            }
        }
    }
    found.sort();
    found
}

/// the romfs folders of the mods in dir, in the order they apply, a later
/// one's file winning: dir/romfs itself, then each dir/<mod>/romfs by name.
pub fn mod_folders(dir: &Path) -> Vec<PathBuf> {
    let mut folders = Vec::new();
    let own = dir.join("romfs");
    if own.is_dir() {
        folders.push(own);
    }
    let mut named: Vec<PathBuf> = std::fs::read_dir(dir)
        .into_iter()
        .flatten()
        .flatten()
        .map(|entry| entry.path().join("romfs"))
        .filter(|romfs| romfs.is_dir() && romfs.parent().and_then(Path::file_name).is_some_and(|name| name != "romfs"))
        .collect();
    named.sort();
    folders.extend(named);
    folders
}

impl Layered {
    /// the level-3 image at romfs.base in image, size long, with the files
    /// of folders over it. none when no folder has a file of the game's.
    pub fn over(image: &[u8], romfs: &RomFs, size: u64, folders: &[PathBuf]) -> Option<Layered> {
        let base = romfs.base as usize;
        let tables_len = romfs.tables_len() as usize;
        let mut tables = image.get(base..base.checked_add(tables_len)?)?.to_vec();
        let file_table = romfs.header.file_meta_offset as usize;
        // a later folder's file takes an earlier one's place
        let mut chosen: std::collections::BTreeMap<u32, (String, PathBuf)> = std::collections::BTreeMap::new();
        let mut unknown = Vec::new();
        for folder in folders {
            for (path, host) in files_under(folder) {
                match romfs.lookup_at(&path) {
                    Ok((entry, _)) => {
                        chosen.insert(entry, (path, host));
                    }
                    Err(_) => unknown.push(path),
                }
            }
        }
        let mut files = Vec::new();
        let mut end = size.next_multiple_of(ALIGN);
        for (entry, (path, host)) in chosen {
            let mapped = std::fs::File::open(&host).and_then(|file| {
                // SAFETY: a mod's file, only ever read; one changed while
                // the game runs changes what the game reads, no more
                unsafe { Mmap::map(&file) }
            });
            let mapped = match mapped {
                Ok(mapped) => mapped,
                Err(error) => {
                    log::warn!("mods: {} could not be read, the game's own file stays, {error}", host.display());
                    continue;
                }
            };
            let at = file_table + entry as usize;
            let Some(fields) = tables.get_mut(at + 0x08..at + 0x18) else {
                log::warn!("mods: {path} has no room in the file table, left out");
                continue;
            };
            // where its data is, from the start of the files' data, and how long
            fields[..8].copy_from_slice(&(end - tables_len as u64).to_le_bytes());
            fields[8..].copy_from_slice(&(mapped.len() as u64).to_le_bytes());
            let length = mapped.len() as u64;
            files.push((end, mapped));
            end = (end + length).next_multiple_of(ALIGN);
        }
        if files.is_empty() {
            if !unknown.is_empty() {
                log::warn!("mods: none of the {} files are files of this game's, {} for one", unknown.len(), unknown[0]);
            }
            return None;
        }
        Some(Layered { tables, original: size, replaced: files.len(), files, size: end, unknown })
    }

    /// how long the image is with the replacements after it.
    pub fn size(&self) -> u64 {
        self.size
    }

    /// reads from the image as the game sees it, at offset from the level-3
    /// image's start, original being that image as it is in the ROM. answers
    /// how many bytes there were.
    pub fn read(&self, original: &[u8], offset: u64, out: &mut [u8]) -> usize {
        if offset >= self.size {
            return 0;
        }
        let count = (out.len() as u64).min(self.size - offset) as usize;
        let out = &mut out[..count];
        out.fill(0);
        let (start, end) = (offset, offset + count as u64);
        // a part of the bytes [from, from + source.len()) that falls in the read
        let mut copy = |from: u64, source: &[u8]| {
            let (low, high) = (start.max(from), end.min(from + source.len() as u64));
            if low < high {
                out[(low - start) as usize..(high - start) as usize].copy_from_slice(&source[(low - from) as usize..(high - from) as usize]);
            }
        };
        let tables = self.tables.len() as u64;
        copy(0, &self.tables);
        if end > tables && start < self.original {
            // the game's own data, as far as the ROM has it
            let have = original.len().min(self.original as usize);
            if (tables as usize) < have {
                copy(tables, &original[tables as usize..have]);
            }
        }
        if end > self.original {
            let first = self.files.partition_point(|(at, file)| at + file.len() as u64 <= start);
            for (at, file) in &self.files[first..] {
                if *at >= end {
                    break;
                }
                copy(*at, file);
            }
        }
        count
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::romfs_build::{self, BuildFile};

    fn image() -> Vec<u8> {
        let file = |path: &str, data: &[u8]| BuildFile { path: path.into(), data: data.to_vec() };
        romfs_build::build(&[file("arc/quest.arc", b"JAPANESE QUEST"), file("arc/item.arc", b"JAPANESE ITEM"), file("table/names.tbl", &[7u8; 5000])])
    }

    fn folder(name: &str, files: &[(&str, &[u8])]) -> PathBuf {
        let dir = std::env::temp_dir().join(format!("zakuro-layered-{}-{name}", std::process::id()));
        let _ = std::fs::remove_dir_all(&dir);
        for (path, data) in files {
            let path = dir.join("romfs").join(path);
            std::fs::create_dir_all(path.parent().unwrap()).unwrap();
            std::fs::write(path, data).unwrap();
        }
        dir
    }

    /// the whole image as the game would read it, in reads of a few sizes.
    fn read_all(layered: &Layered, original: &[u8]) -> Vec<u8> {
        let mut all = Vec::new();
        let mut offset = 0u64;
        for step in [1usize, 7, 4096, 13, 100_000].iter().cycle() {
            let mut part = vec![0xAAu8; *step];
            let count = layered.read(original, offset, &mut part);
            if count == 0 {
                break;
            }
            all.extend_from_slice(&part[..count]);
            offset += count as u64;
        }
        all
    }

    fn file<'a>(image: &'a [u8], path: &str) -> &'a [u8] {
        let romfs = RomFs::parse_level3(image, 0).unwrap();
        let entry = romfs.lookup(path).unwrap();
        let at = romfs.file_data_offset(&entry) as usize;
        &image[at..at + entry.data_size as usize]
    }

    #[test]
    fn a_mods_file_takes_the_games_place_and_the_rest_stays() {
        let original = image();
        let romfs = RomFs::parse_level3(&original, 0).unwrap();
        let longer = vec![3u8; 9000];
        let dir = folder("replace", &[("arc/quest.arc", b"ENGLISH QUEST, LONGER THAN IT WAS"), ("table/names.tbl", &longer), ("arc/new.arc", b"not one of the game's")]);
        let layered = Layered::over(&original, &romfs, original.len() as u64, &mod_folders(&dir)).unwrap();
        assert_eq!(layered.replaced, 2);
        assert_eq!(layered.unknown, ["arc/new.arc"]);
        let seen = read_all(&layered, &original);
        assert_eq!(seen.len() as u64, layered.size());
        assert_eq!(file(&seen, "arc/quest.arc"), b"ENGLISH QUEST, LONGER THAN IT WAS");
        assert_eq!(file(&seen, "table/names.tbl"), &longer[..]);
        assert_eq!(file(&seen, "arc/item.arc"), b"JAPANESE ITEM", "a file no mod has is the game's own");
        // all the game had is where it was, but the two entries
        let changed = seen[..original.len()].iter().zip(&original).filter(|(a, b)| a != b).count();
        assert!(changed > 0 && changed <= 32, "{changed} bytes of the image changed");
        let _ = std::fs::remove_dir_all(dir);
    }

    #[test]
    fn a_later_mod_wins_and_no_mod_is_no_layer() {
        let original = image();
        let romfs = RomFs::parse_level3(&original, 0).unwrap();
        let dir = folder("order", &[("arc/item.arc", b"FIRST")]);
        let second = dir.join("zz-second").join("romfs").join("arc");
        std::fs::create_dir_all(&second).unwrap();
        std::fs::write(second.join("ITEM.ARC"), b"SECOND").unwrap();
        let folders = mod_folders(&dir);
        assert_eq!(folders.len(), 2);
        let layered = Layered::over(&original, &romfs, original.len() as u64, &folders).unwrap();
        assert_eq!(layered.replaced, 1);
        assert_eq!(file(&read_all(&layered, &original), "arc/item.arc"), b"SECOND", "by name, whatever its case");
        let empty = folder("none", &[("nothing/here.bin", b"x")]);
        assert!(Layered::over(&original, &romfs, original.len() as u64, &mod_folders(&empty)).is_none());
        assert!(mod_folders(&std::env::temp_dir().join("zakuro-layered-not-there")).is_empty());
        let _ = (std::fs::remove_dir_all(dir), std::fs::remove_dir_all(empty));
    }
}
