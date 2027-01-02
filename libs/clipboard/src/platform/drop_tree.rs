use base::{
    file_drop::MAX_ENTRIES,
    message_proto::{FileEntry, FileType},
};
use hbb_common::{
    anyhow::{bail, ensure, Context},
    ResultType,
};
use std::collections::HashMap;

#[derive(Default)]
pub(super) struct Node {
    pub name: String,
    pub size: Option<u64>,
    pub modified: u64,
    pub children: Vec<usize>,
}

// Node zero is the drop itself. Every other node maps to wire index n - 1.
pub(super) fn tree(files: &[FileEntry]) -> ResultType<Vec<Node>> {
    ensure!(
        (1..=MAX_ENTRIES).contains(&files.len()),
        "Invalid file count"
    );
    let mut nodes = vec![Node::default()];
    let mut paths = HashMap::<&str, usize>::new();
    for file in files {
        let (parent, name) = match file.name.rsplit_once('\\') {
            None => (0, file.name.as_str()),
            Some((path, name)) => (*paths.get(path).context("Missing parent folder")?, name),
        };
        ensure!(nodes[parent].size.is_none(), "Parent is not a folder");
        ensure!(
            !matches!(name, "" | "." | "..") && !name.contains(['/', ':', '\0']),
            "Invalid file name"
        );
        let size = match file.entry_type.enum_value() {
            Ok(FileType::Dir) => None,
            Ok(FileType::File) => Some(file.size),
            _ => bail!("Invalid file type"),
        };
        let id = nodes.len();
        ensure!(
            paths.insert(&file.name, id).is_none(),
            "Duplicate file name"
        );
        nodes[parent].children.push(id);
        nodes.push(Node {
            name: name.to_owned(),
            size,
            modified: file.modified_time,
            children: Vec::new(),
        });
    }
    Ok(nodes)
}

#[cfg(test)]
mod tests {
    use super::*;

    fn entry(name: &str, kind: FileType) -> FileEntry {
        FileEntry {
            name: name.into(),
            entry_type: kind.into(),
            size: 7,
            modified_time: 12,
            ..Default::default()
        }
    }

    #[test]
    fn preserves_stream_indices_for_nested_files() {
        let files = [
            entry("folder", FileType::Dir),
            entry("folder\\résumé.txt", FileType::File),
            entry("other.txt", FileType::File),
        ];
        let nodes = tree(&files).unwrap();
        assert_eq!(nodes[0].children, [1, 3]);
        assert_eq!(nodes[1].children, [2]);
        assert_eq!(nodes[2].name, "résumé.txt");
        assert_eq!(nodes[2].size, Some(7));
        assert_eq!(nodes[2].modified, 12);
    }

    #[test]
    fn rejects_names_that_cannot_be_placed_inside_the_drop() {
        for name in [
            "../x",
            "\\x",
            "..",
            ".",
            "x\0y",
            "missing\\x",
            "file\\x",
            "file",
        ] {
            let files = [entry("file", FileType::File), entry(name, FileType::File)];
            assert!(tree(&files).is_err(), "{name}");
        }
    }
}
