// What the preview asks Zip to do, as the address that Zip takes it by (its command Zip.from.preview). The same as ZipRequest
// in Apple/Sources/ZipDirectory.

/// Opens `archive`, or extracts the one item in it whose path in the archive is `item`; Zip asks where to.
export function requestFor(archive, item = null, isFolder = false) {
    let text = `archive=${encodeURIComponent(archive)}`;
    if (item !== null)
        text += `&${isFolder ? 'folder' : 'file'}=${encodeURIComponent(item)}`;
    return `zip://exe?commandID=Zip.from.preview&text=${encodeURIComponent(text)}`;
}
