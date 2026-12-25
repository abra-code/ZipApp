/*
 * zip_container - the zip container format, as far as editing one needs it.
 *
 * libarchive reads and writes whole archives but cannot change one in place:
 * rewriting through it recompresses every entry, and an encrypted entry cannot
 * be rewritten without its password. Adding and deleting need neither. A zip is
 * a run of self-contained entries followed by a directory of them, so an edit
 * copies the bytes of the entries that stay and writes a new directory.
 *
 * Everything read from a file here is untrusted. A directory that does not
 * describe the file exactly (overlapping entries, a wrong count, data that runs
 * past its neighbor) is refused rather than guessed at, because the caller is
 * about to replace the user's archive with the result.
 */
#pragma once

#include <cstdint>
#include <stdexcept>
#include <string>
#include <vector>

namespace zip {

/* The archive cannot be read, or not safely edited; what() says why. */
struct FormatError : std::runtime_error {
    using std::runtime_error::runtime_error;
};
/* A read or write failed; what() carries the system's reason. */
struct IoError : std::runtime_error {
    using std::runtime_error::runtime_error;
};

struct Entry {
    std::string fixed;          /* the 46 fixed bytes of the directory record */
    std::string name;           /* as stored: bytes in no declared encoding */
    std::string extra;          /* without the Zip64 field, which is rebuilt on writing */
    std::string comment;
    uint16_t flags = 0;
    uint32_t crc = 0;
    uint64_t compressed = 0;
    uint64_t uncompressed = 0;
    uint64_t offset = 0;        /* of the local header, from the start of the FILE */
    uint64_t length = 0;        /* local header, data and data descriptor */

    /* The local header's own copy of the name, which can differ from the
     * directory's. It is the one libarchive lists, so it is the one the user
     * chose the entry by. */
    std::string local_name;
    std::string unicode_name;   /* from its valid Unicode Path extra field, else empty */
    uint16_t local_flags = 0;

    bool is_directory() const;
};

struct Directory {
    std::vector<Entry> entries; /* in directory order */
    std::string comment;
    uint64_t start = 0;         /* where the directory begins, from the start of the file */
    uint64_t prefix = 0;        /* bytes before the first entry (a self-extractor's program) */
    std::string token;          /* changes whenever the directory does */
};

constexpr uint16_t FLAG_UTF8 = 0x0800;

/* Read the directory of the zip that occupies [begin, end) of <fd>. */
Directory read_directory(int fd, uint64_t begin, uint64_t end);

/* Append bytes [offset, offset + length) of <from> to <to>. */
void copy_range(int from, uint64_t offset, uint64_t length, int to);

/* Append a directory for <entries>, whose offsets are already final. <at> is
 * the current end of <fd>. */
void write_directory(int fd, uint64_t at, const std::vector<Entry> &entries,
                     const std::string &comment);

}  // namespace zip
