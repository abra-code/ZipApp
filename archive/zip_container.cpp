/* See zip_container.h. Field layouts are from PKWARE's APPNOTE.TXT, whose
 * section numbers are given where a layout is used. */
#include "zip_container.h"

#include <algorithm>
#include <cerrno>
#include <cstring>
#include <sys/stat.h>
#include <unistd.h>

namespace zip {
namespace {

constexpr uint32_t SIG_LOCAL = 0x04034b50;
constexpr uint32_t SIG_DESCRIPTOR = 0x08074b50;
constexpr uint32_t SIG_CENTRAL = 0x02014b50;
constexpr uint32_t SIG_END = 0x06054b50;
constexpr uint32_t SIG_END64 = 0x06064b50;
constexpr uint32_t SIG_LOCATOR64 = 0x07064b50;

constexpr size_t LOCAL_SIZE = 30;
constexpr size_t CENTRAL_SIZE = 46;
constexpr size_t END_SIZE = 22;
constexpr size_t END64_SIZE = 56;
constexpr size_t LOCATOR64_SIZE = 20;
constexpr size_t MAX16 = 0xFFFF;
constexpr uint64_t MAX32 = 0xFFFFFFFF;

constexpr uint16_t FLAG_DESCRIPTOR = 0x0008;
constexpr uint16_t EXTRA_ZIP64 = 0x0001;
constexpr uint16_t EXTRA_UNICODE_PATH = 0x7075;

uint64_t get(const std::string &s, size_t at, size_t bytes)
{
    uint64_t v = 0;
    for (size_t i = bytes; i-- > 0; )
        v = (v << 8) | static_cast<unsigned char>(s.at(at + i));
    return v;
}
uint16_t get16(const std::string &s, size_t at) { return (uint16_t)get(s, at, 2); }
uint32_t get32(const std::string &s, size_t at) { return (uint32_t)get(s, at, 4); }
uint64_t get64(const std::string &s, size_t at) { return get(s, at, 8); }

void put(std::string &s, uint64_t v, size_t bytes)
{
    for (size_t i = 0; i < bytes; i++)
        s += (char)((v >> (8 * i)) & 0xFF);
}
void set(std::string &s, size_t at, uint64_t v, size_t bytes)
{
    for (size_t i = 0; i < bytes; i++)
        s.at(at + i) = (char)((v >> (8 * i)) & 0xFF);
}

uint32_t crc32(const std::string &s)
{
    uint32_t c = 0xFFFFFFFF;
    for (char ch : s) {
        c ^= static_cast<unsigned char>(ch);
        for (int k = 0; k < 8; k++)
            c = (c >> 1) ^ ((c & 1) ? 0xEDB88320 : 0);
    }
    return ~c;
}

std::string read_at(int fd, uint64_t offset, uint64_t length)
{
    std::string out((size_t)length, '\0');
    size_t done = 0;
    while (done < out.size()) {
        ssize_t n = pread(fd, &out[done], out.size() - done, (off_t)(offset + done));
        if (n < 0 && errno == EINTR)
            continue;
        if (n < 0)
            throw IoError(std::string("cannot read the archive: ") + strerror(errno));
        if (n == 0)
            throw FormatError("the archive ends unexpectedly");
        done += (size_t)n;
    }
    return out;
}

void write_all(int fd, const char *data, size_t length)
{
    while (length > 0) {
        ssize_t n = write(fd, data, length);
        if (n < 0 && errno == EINTR)
            continue;
        if (n < 0)
            throw IoError(std::string("cannot write the archive: ") + strerror(errno));
        data += n;
        length -= (size_t)n;
    }
}

/* Take the Zip64 field out of <e>.extra, applying it to the sizes and offset it
 * stands in for (4.5.3). A malformed tail is kept as it is: readers ignore it,
 * and it is not ours to repair. */
void take_zip64_field(Entry &e, uint64_t &offset)
{
    std::string kept;
    size_t at = 0;
    const std::string &x = e.extra;
    while (at + 4 <= x.size()) {
        uint16_t id = get16(x, at);
        size_t size = get16(x, at + 2);
        if (at + 4 + size > x.size())
            break;
        if (id == EXTRA_ZIP64) {
            size_t p = at + 4, field_end = p + size;
            for (uint64_t *v : { &e.uncompressed, &e.compressed, &offset }) {
                if (*v != MAX32)
                    continue;
                if (p + 8 > field_end)
                    throw FormatError("an entry's large-file sizes are incomplete");
                *v = get64(x, p);
                p += 8;
            }
        } else {
            kept.append(x, at, 4 + size);
        }
        at += 4 + size;
    }
    kept.append(x, at, std::string::npos);
    e.extra = std::move(kept);
}

/* The name in the Unicode Path field of the extra fields <x> (4.6.9), or "" when
 * there is none or it was made for another name than <name>. */
std::string unicode_path(const std::string &x, const std::string &name)
{
    for (size_t at = 0; at + 4 <= x.size(); ) {
        size_t size = get16(x, at + 2);
        if (at + 4 + size > x.size())
            break;
        if (get16(x, at) == EXTRA_UNICODE_PATH && size > 5 && x[at + 4] == 1 &&
            get32(x, at + 5) == crc32(name)) {
            return x.substr(at + 9, size - 5);
        }
        at += 4 + size;
    }
    return std::string();
}

/* The size of the data descriptor at the start of <d>, or 0 when none matches
 * (4.3.9: the signature is optional and the sizes have 4 or 8 bytes). The wide
 * forms go first: for an empty entry both match, and only the wide one accounts
 * for all of its zero bytes - what follows an entry begins with a signature. */
size_t descriptor_size(const std::string &d, const Entry &e)
{
    for (size_t width : { size_t(8), size_t(4) }) {
        for (size_t lead : { size_t(4), size_t(0) }) {
            size_t total = lead + 4 + 2 * width;
            if (d.size() < total)
                continue;
            if (lead != 0 && get32(d, 0) != SIG_DESCRIPTOR)
                continue;
            uint64_t mask = (width == 8) ? UINT64_MAX : MAX32;
            if (get32(d, lead) == e.crc &&
                get(d, lead + 4, width) == (e.compressed & mask) &&
                get(d, lead + 4 + width, width) == (e.uncompressed & mask)) {
                return total;
            }
        }
    }
    return 0;
}

/* Work out how many bytes each entry occupies. Its neighbor (or the directory)
 * is the limit; anything between the two belongs to no entry - what other tools
 * leave behind when they delete one - and is not carried along. */
void measure_entries(int fd, Directory &dir)
{
    std::vector<Entry *> by_offset;
    by_offset.reserve(dir.entries.size());
    for (Entry &e : dir.entries)
        by_offset.push_back(&e);
    std::sort(by_offset.begin(), by_offset.end(),
              [](const Entry *a, const Entry *b) { return a->offset < b->offset; });
    dir.prefix = by_offset.empty() ? dir.start : by_offset.front()->offset;

    for (size_t i = 0; i < by_offset.size(); i++) {
        Entry &e = *by_offset[i];
        uint64_t limit = (i + 1 < by_offset.size()) ? by_offset[i + 1]->offset : dir.start;
        if (limit < e.offset || limit - e.offset < LOCAL_SIZE)
            throw FormatError("two entries overlap, or one runs into the directory");
        uint64_t room = limit - e.offset;
        std::string local = read_at(fd, e.offset, LOCAL_SIZE);
        if (get32(local, 0) != SIG_LOCAL)
            throw FormatError("the directory points at something that is not an entry");
        size_t name_size = get16(local, 26), extra_size = get16(local, 28);
        uint64_t header = LOCAL_SIZE + name_size + extra_size;
        if (header > room || e.compressed > room - header)
            throw FormatError("two entries overlap, or one runs into the directory");
        std::string rest_of_header = read_at(fd, e.offset + LOCAL_SIZE, name_size + extra_size);
        e.local_name = rest_of_header.substr(0, name_size);
        e.unicode_name = unicode_path(rest_of_header.substr(name_size), e.local_name);
        e.local_flags = get16(local, 6);
        e.length = header + e.compressed;
        if (((e.flags | e.local_flags) & FLAG_DESCRIPTOR) != 0) {
            uint64_t rest = room - e.length;
            size_t size = descriptor_size(
                read_at(fd, e.offset + e.length, std::min<uint64_t>(rest, 24)), e);
            /* A descriptor we do not recognize: carry everything up to the
             * neighbor, so nothing the entry may need is lost. */
            e.length = (size != 0) ? e.length + size : room;
        }
    }
}

}  // namespace

bool Entry::is_directory() const
{
    if (!local_name.empty() && local_name.back() == '/')
        return true;
    uint8_t made_by = (uint8_t)fixed.at(5);
    uint32_t attributes = get32(fixed, 38);
    if (made_by == 3 || made_by == 19)          /* Unix, macOS: a file mode in the high half */
        return S_ISDIR((mode_t)(attributes >> 16));
    return made_by == 0 && (attributes & 0x10) != 0;    /* MS-DOS directory attribute */
}

Directory read_directory(int fd, uint64_t begin, uint64_t end)
{
    /* The end record is last, behind a comment of at most 64 KB (4.3.16). */
    uint64_t size = end - begin;
    if (size < END_SIZE)
        throw FormatError("not a zip archive");
    uint64_t tail_size = std::min<uint64_t>(size, END_SIZE + MAX16);
    uint64_t tail_at = end - tail_size;
    std::string tail = read_at(fd, tail_at, tail_size);
    size_t at = tail.size() - END_SIZE + 1;
    bool found = false;
    while (!found && at > 0) {
        at--;
        found = get32(tail, at) == SIG_END &&
                at + END_SIZE + get16(tail, at + 20) <= tail.size();
    }
    if (!found)
        throw FormatError("not a zip archive");

    Directory dir;
    dir.comment = tail.substr(at + END_SIZE, get16(tail, at + 20));
    uint64_t disk = get16(tail, at + 4), directory_disk = get16(tail, at + 6);
    uint64_t count_here = get16(tail, at + 8), count = get16(tail, at + 10);
    uint64_t directory_size = get32(tail, at + 12), stated = get32(tail, at + 16);
    uint64_t directory_end = tail_at + at;

    /* Zip64 (4.3.14, 4.3.15). The record normally sits right before its
     * locator; looking there first also finds it behind a self-extractor. */
    if (directory_end >= begin + LOCATOR64_SIZE + END64_SIZE) {
        std::string locator = read_at(fd, directory_end - LOCATOR64_SIZE, LOCATOR64_SIZE);
        if (get32(locator, 0) == SIG_LOCATOR64) {
            uint64_t record_at = directory_end - LOCATOR64_SIZE - END64_SIZE;
            std::string record = read_at(fd, record_at, END64_SIZE);
            if (get32(record, 0) != SIG_END64) {
                uint64_t pointed = get64(locator, 8);
                if (pointed > size - END64_SIZE)
                    throw FormatError("the large-archive record is missing");
                record_at = begin + pointed;
                record = read_at(fd, record_at, END64_SIZE);
                if (get32(record, 0) != SIG_END64 || record_at >= directory_end)
                    throw FormatError("the large-archive record is missing");
            }
            disk = get32(record, 16);
            directory_disk = get32(record, 20);
            count_here = get64(record, 24);
            count = get64(record, 32);
            directory_size = get64(record, 40);
            stated = get64(record, 48);
            directory_end = record_at;
        }
    }
    if (disk != 0 || directory_disk != 0 || count_here != count)
        throw FormatError("archives split over several files are not supported");
    if (directory_size > directory_end - begin)
        throw FormatError("the archive's directory is damaged");

    /* Offsets are counted from the start of the archive, which is not the start
     * of the file when a program was put in front of it without adjusting them.
     * Trust the stated position if a directory is there, else go by the end (an
     * empty directory has nothing to recognize it by). */
    uint64_t by_end = directory_end - directory_size;
    uint64_t shift = 0;
    bool as_stated = directory_size >= CENTRAL_SIZE &&
                     stated <= directory_end - begin &&
                     directory_size <= directory_end - begin - stated &&
                     get32(read_at(fd, begin + stated, 4), 0) == SIG_CENTRAL;
    if (as_stated) {
        dir.start = begin + stated;
    } else {
        if (by_end - begin < stated)
            throw FormatError("the archive's directory is damaged");
        dir.start = by_end;
        shift = by_end - begin - stated;
    }

    std::string raw = read_at(fd, dir.start, directory_size);
    size_t p = 0;
    while (p + CENTRAL_SIZE <= raw.size() && get32(raw, p) == SIG_CENTRAL) {
        Entry e;
        e.fixed = raw.substr(p, CENTRAL_SIZE);
        size_t name_size = get16(raw, p + 28), extra_size = get16(raw, p + 30);
        size_t comment_size = get16(raw, p + 32);
        if (name_size + extra_size + comment_size > raw.size() - p - CENTRAL_SIZE)
            throw FormatError("the archive's directory is damaged");
        p += CENTRAL_SIZE;
        e.name = raw.substr(p, name_size);
        e.extra = raw.substr(p + name_size, extra_size);
        e.comment = raw.substr(p + name_size + extra_size, comment_size);
        p += name_size + extra_size + comment_size;
        e.flags = get16(e.fixed, 8);
        e.crc = get32(e.fixed, 16);
        e.compressed = get32(e.fixed, 20);
        e.uncompressed = get32(e.fixed, 24);
        uint64_t offset = get32(e.fixed, 42);
        take_zip64_field(e, offset);
        if (offset >= size || begin + shift + offset >= dir.start)
            throw FormatError("the directory points outside the archive");
        e.offset = begin + shift + offset;
        dir.entries.push_back(std::move(e));
    }
    /* Writers without Zip64 let the 16-bit count wrap; the low bits still agree. */
    if ((dir.entries.size() & MAX16) != (count & MAX16))
        throw FormatError("the archive's directory is damaged");

    char token[64];
    snprintf(token, sizeof token, "%08x-%llu-%llu", (unsigned)crc32(raw),
             (unsigned long long)dir.entries.size(), (unsigned long long)size);
    dir.token = token;
    measure_entries(fd, dir);
    return dir;
}

void copy_range(int from, uint64_t offset, uint64_t length, int to)
{
    std::string buffer((size_t)std::min<uint64_t>(length, 1 << 20), '\0');
    while (length > 0) {
        size_t want = (size_t)std::min<uint64_t>(length, buffer.size());
        ssize_t n = pread(from, &buffer[0], want, (off_t)offset);
        if (n < 0 && errno == EINTR)
            continue;
        if (n < 0)
            throw IoError(std::string("cannot read the archive: ") + strerror(errno));
        if (n == 0)
            throw FormatError("the archive ends unexpectedly");
        write_all(to, buffer.data(), (size_t)n);
        offset += (uint64_t)n;
        length -= (uint64_t)n;
    }
}

void write_directory(int fd, uint64_t at, const std::vector<Entry> &entries,
                     const std::string &comment)
{
    std::string out;
    uint64_t written = 0;
    for (const Entry &e : entries) {
        std::string zip64;
        std::string fixed = e.fixed;
        const struct { size_t field; uint64_t value; } wide[] = {
            { 24, e.uncompressed }, { 20, e.compressed }, { 42, e.offset }
        };
        for (const auto &w : wide) {
            if (w.value >= MAX32)
                put(zip64, w.value, 8);
            set(fixed, w.field, std::min(w.value, MAX32), 4);
        }
        /* Some writers put 0xFFFF here and the disk in the Zip64 field, which is
         * not carried along. Only single-file archives get this far. */
        set(fixed, 34, 0, 2);
        std::string extra;
        if (!zip64.empty()) {
            put(extra, EXTRA_ZIP64, 2);
            put(extra, zip64.size(), 2);
            extra += zip64;
            if (get16(fixed, 6) < 45)
                set(fixed, 6, 45, 2);           /* version needed to extract: 4.5 */
        }
        extra += e.extra;
        if (extra.size() > MAX16)
            throw FormatError("an entry's extra fields are too long");
        set(fixed, 30, extra.size(), 2);
        out += fixed;
        out += e.name;
        out += extra;
        out += e.comment;
        if (out.size() > (1 << 20)) {
            write_all(fd, out.data(), out.size());
            written += out.size();
            out.clear();
        }
    }
    uint64_t size = written + out.size();
    uint64_t count = entries.size();
    if (count >= MAX16 || size >= MAX32 || at >= MAX32) {
        put(out, SIG_END64, 4);
        put(out, END64_SIZE - 12, 8);
        put(out, 45 | (3 << 8), 2);
        put(out, 45, 2);
        put(out, 0, 4);
        put(out, 0, 4);
        put(out, count, 8);
        put(out, count, 8);
        put(out, size, 8);
        put(out, at, 8);
        put(out, SIG_LOCATOR64, 4);
        put(out, 0, 4);
        put(out, at + size, 8);
        put(out, 1, 4);
    }
    put(out, SIG_END, 4);
    put(out, 0, 2);
    put(out, 0, 2);
    put(out, std::min<uint64_t>(count, MAX16), 2);
    put(out, std::min<uint64_t>(count, MAX16), 2);
    put(out, std::min(size, MAX32), 4);
    put(out, std::min(at, MAX32), 4);
    put(out, comment.size(), 2);
    out += comment;
    write_all(fd, out.data(), out.size());
}

}  // namespace zip
