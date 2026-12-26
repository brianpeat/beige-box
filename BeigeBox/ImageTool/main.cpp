/*
 *  beigebox-image - Turns Disk Copy images into plain disk images
 *
 *  Beige Box (Basilisk II) is free software; you can redistribute it and/or modify
 *  it under the terms of the GNU General Public License as published by
 *  the Free Software Foundation; either version 2 of the License, or
 *  (at your option) any later version.
 *
 *  beigebox-image kind <image>            prints "convert" (needs converting), "plain" (a
 *                                         Disk Copy image that is already a plain disk),
 *                                         "damaged" (packed, but its map is missing) or "none"
 *  beigebox-image convert <image> <dir>   writes the plain disk into a folder and prints its path,
 *                                         or prints the reason if it can't. The name has the disk's
 *                                         checksum in it: converting it again finds the same file
 *
 *  beigebox-image old <image>             prints "yes" if it's an old Mac's disk that today's macOS
 *                                         can't read, or "no"
 *
 *  Handles Disk Copy 4.2 and Disk Copy 6 (NDIF) images: uncompressed, ADC (Disk Copy)
 *  and ShrinkWrap 3, also inside MacBinary files. An NDIF image keeps the map of its
 *  blocks in the resource fork ('bcem' 128), so a copy that lost it can't be read.
 *
 *  It is a program of its own so that a broken image can't take the emulator down.
 */

#include <cstdint>
#include <cstdio>
#include <cstring>
#include <stdexcept>
#include <string>
#include <vector>
#include <sys/stat.h>
#include <sys/xattr.h>
#include <unistd.h>

typedef std::vector<uint8_t> Bytes;

static const uint64_t MAX_DISK = 2ull << 30;		// System 7 can't use anything bigger

struct Failure : std::runtime_error { using std::runtime_error::runtime_error; };

static const char *DAMAGED = "The image is damaged or incomplete.";

static uint32_t be(const Bytes &d, size_t o, int n = 4)
{
	if (o > d.size() || d.size() - o < size_t(n))
		throw Failure(DAMAGED);
	uint32_t v = 0;
	while (n--)
		v = v << 8 | d[o++];
	return v;
}

static Bytes part(const Bytes &d, uint64_t o, uint64_t n)
{
	if (o > d.size() || d.size() - o < n)
		throw Failure(DAMAGED);
	return Bytes(d.begin() + o, d.begin() + o + n);
}


/*
 *  Reading the file: data fork and resource fork
 */

struct Forks { Bytes data, rsrc; };

static Bytes read_file(const std::string &path)
{
	FILE *f = fopen(path.c_str(), "rb");
	if (!f)
		throw Failure("The file could not be opened.");
	Bytes d;
	fseeko(f, 0, SEEK_END);
	off_t size = ftello(f);
	rewind(f);
	if (size < 0 || uint64_t(size) > MAX_DISK + 65536) {
		fclose(f);
		throw Failure("The file is too large to be a classic Mac disk image.");
	}
	d.resize(size);
	size_t got = size ? fread(d.data(), 1, size, f) : 0;
	fclose(f);
	if (got != size_t(size))
		throw Failure("The file could not be read.");
	return d;
}

static uint16_t crc16(const uint8_t *p, size_t n)
{
	uint16_t c = 0;
	while (n--) {
		c ^= *p++ << 8;
		for (int i = 0; i < 8; i++)
			c = c & 0x8000 ? c << 1 ^ 0x1021 : c << 1;
	}
	return c;
}

static bool is_macbinary(const Bytes &h)
{
	return h.size() >= 128 && h[0] == 0 && h[1] >= 1 && h[1] <= 63 && h[74] == 0
		&& be(h, 124, 2) != 0 && be(h, 124, 2) == crc16(h.data(), 124);
}

static Forks read_forks(const std::string &path)
{
	Forks f;
	f.data = read_file(path);
	ssize_t n = getxattr(path.c_str(), XATTR_RESOURCEFORK_NAME, NULL, 0, 0, 0);
	if (n > 0) {
		f.rsrc.resize(n);
		n = getxattr(path.c_str(), XATTR_RESOURCEFORK_NAME, f.rsrc.data(), n, 0, 0);
		f.rsrc.resize(n > 0 ? n : 0);
	}
	if (f.rsrc.empty() && is_macbinary(f.data)) {
		uint64_t dlen = be(f.data, 83), rlen = be(f.data, 87);
		uint64_t start = 128 + (uint64_t(be(f.data, 120, 2)) + 127) / 128 * 128;
		f.rsrc = part(f.data, start + (dlen + 127) / 128 * 128, rlen);
		f.data = part(f.data, start, dlen);
	}
	return f;
}

// First resource of a type; empty if there is none
static Bytes resource(const Bytes &r, const char *type)
{
	if (r.size() < 16)
		return Bytes();
	uint64_t data = be(r, 0), map = be(r, 4), types = map + be(r, map + 24, 2);
	int count = (be(r, types, 2) + 1) & 0xffff;
	for (int i = 0; i < count; i++) {
		uint64_t t = types + 2 + 8 * i;
		if (be(r, t) != uint32_t(type[0] << 24 | type[1] << 16 | type[2] << 8 | type[3]))
			continue;
		uint64_t at = data + be(r, types + be(r, t + 6, 2) + 5, 3);
		return part(r, at + 4, be(r, at));
	}
	return Bytes();
}


/*
 *  ADC (Apple Data Compression)
 */

static void copy_back(Bytes &out, size_t distance, size_t count, size_t limit)
{
	if (distance == 0 || distance > out.size() || out.size() + count > limit)
		throw Failure(DAMAGED);
	while (count--)
		out.push_back(out[out.size() - distance]);
}

static Bytes unpack_adc(const Bytes &in, size_t size)
{
	Bytes out;
	out.reserve(size);
	size_t i = 0;
	while (i < in.size() && out.size() < size) {
		uint8_t c = in[i];
		if (c & 0x80) {
			size_t n = (c & 0x7f) + 1;
			if (in.size() - i - 1 < n || out.size() + n > size)
				throw Failure(DAMAGED);
			out.insert(out.end(), in.begin() + i + 1, in.begin() + i + 1 + n);
			i += n + 1;
		} else if (c & 0x40) {
			copy_back(out, be(in, i + 1, 2) + 1, (c & 0x3f) + 4, size);
			i += 3;
		} else {
			copy_back(out, ((c & 3) << 8 | be(in, i + 1, 1)) + 1, (c >> 2) + 3, size);
			i += 2;
		}
	}
	return out;
}


/*
 *  ShrinkWrap 3: StuffIt's "installer" method (14) with smaller tables.
 *  A block has a 16-byte header (packed size with the header, unpacked size, both
 *  little-endian, and two more longs), a code table for bytes and copy lengths, one
 *  for copy distances, then the codes. Bits are taken from the low end of each byte.
 */

class BitReader {
public:
	BitReader(const Bytes &d, size_t byte) : data(d), pos(byte * 8) {}
	uint32_t bits(int n)
	{
		uint32_t v = 0;
		for (int i = 0; i < n; i++, pos++) {
			if (pos >> 3 >= data.size())
				throw Failure(DAMAGED);
			v |= uint32_t(data[pos >> 3] >> (pos & 7) & 1) << i;
		}
		return v;
	}
	void align() { pos = (pos + 7) & ~size_t(7); }
private:
	const Bytes &data;
	size_t pos;
};

class CodeTable {
public:
	CodeTable(BitReader &in, int size)
	{
		bool zeros = in.bits(1);
		int width = in.bits(2) + 2;
		int base = in.bits(3) + 1;
		bool nested = in.bits(2) & 1;
		int repeat = (1 << width) - 1, zero = zeros ? repeat - 1 : -1;
		std::vector<int> length;
		if (nested) {
			if (size <= 32 && size <= 1 << width)
				throw Failure(DAMAGED);		// Tables must get smaller, or this would never end
			CodeTable t(in, 1 << width);
			read_lengths(length, size, repeat, zero, base, [&] { return t.next(in); });
		} else
			read_lengths(length, size, repeat, zero, base, [&] { return int(in.bits(width)); });
		in.align();
		build(length);
	}
	int next(BitReader &in) const
	{
		int n = 0;
		do {
			n = tree[n].to[in.bits(1)];
			if (n == 0)
				throw Failure(DAMAGED);
		} while (n > 0);
		return -n - 1;
	}

private:
	struct Node { int to[2]; };		// > 0: next node, < 0: symbol (-1 - symbol), 0: unused
	std::vector<Node> tree;

	template <class F> static void read_lengths(std::vector<int> &length, int size, int repeat, int zero, int base, F next)
	{
		while (int(length.size()) < size) {
			int v = next();
			if (v == zero)
				length.push_back(0);
			else if (v == repeat) {
				int n = next() + 3;
				if (length.empty() || int(length.size()) + n > size)
					throw Failure(DAMAGED);
				length.insert(length.end(), n, length.back());
			} else
				length.push_back(v + base);
		}
	}

	// This has to be the packer's own (unstable) quicksort: codes of the same length
	// are given out in the order it leaves them in
	static void sort(int first, int last, std::vector<int> &len, std::vector<int> &sym)
	{
		auto swap = [&](int a, int b) { std::swap(len[a], len[b]); std::swap(sym[a], sym[b]); };
		while (last - first > 1) {
			int i = first, j = last;
			do {
				while (++i < last && len[first] > len[i]) ;
				while (--j > first && len[first] < len[j]) ;
				if (j > i)
					swap(i, j);
			} while (j > i);
			if (first == j) {
				first++;
				continue;
			}
			swap(first, j);
			i = j + 1;
			if (last - i <= j - first) {
				sort(i, last, len, sym);
				last = j;
			} else {
				sort(first, j, len, sym);
				first = i;
			}
		}
	}

	void build(std::vector<int> len)
	{
		int size = int(len.size());
		std::vector<int> sym(size);
		for (int i = 0; i < size; i++)
			sym[i] = i;
		sort(0, size, len, sym);
		tree.assign(1, Node{{0, 0}});
		uint64_t code = 0;
		int before = 0;
		for (int i = 0; i < size; i++) {
			if (len[i] == 0)
				continue;
			code <<= len[i] - before;
			before = len[i];
			if (code >> before)
				throw Failure(DAMAGED);		// More codes than fit
			int n = 0;
			for (int b = before - 1; b >= 0; b--) {
				int bit = code >> b & 1;
				if (b == 0)
					tree[n].to[bit] = -1 - sym[i];
				else {
					if (tree[n].to[bit] == 0) {
						tree.push_back(Node{{0, 0}});
						tree[n].to[bit] = int(tree.size()) - 1;
					}
					n = tree[n].to[bit];
				}
			}
			code++;
		}
	}
};

static Bytes unpack_shrinkwrap(const Bytes &in, size_t size)
{
	if (in.size() < 16 || (in[4] | in[5] << 8 | in[6] << 16 | uint32_t(in[7]) << 24) != size)
		throw Failure(DAMAGED);
	BitReader bits(in, 16);
	CodeTable bytes(bits, 256 + 20), distances(bits, 16);
	int base[20], extra[20];
	for (int i = 0, b = 4; i < 20; i++) {
		base[i] = b;
		extra[i] = i < 2 ? 0 : (i - 2) / 2;
		b += 1 << extra[i];
	}
	Bytes out;
	out.reserve(size);
	while (out.size() < size) {
		int c = bytes.next(bits);
		if (c < 256) {
			out.push_back(c);
			continue;
		}
		size_t count = base[c - 256] + bits.bits(extra[c - 256]);
		int d = distances.next(bits);
		copy_back(out, (size_t(1) << d) + bits.bits(d), count, size);
	}
	return out;
}


/*
 *  Disk Copy 6 (NDIF)
 */

enum { MAP_SECTORS = 68, MAP_BASE = 76, MAP_CRC = 80, MAP_COUNT = 124, MAP_BLOCKS = 128 };
enum { BLOCK_ZERO = 0, BLOCK_RAW = 2, BLOCK_KENCODE = 0x80, BLOCK_ADC = 0x83, BLOCK_SHRINKWRAP = 0xf0, BLOCK_END = 0xff };

// Disk Copy's checksum: CRC-32's polynomial, shifted the wrong way round
static uint32_t disk_copy_crc(const Bytes &d)
{
	uint32_t table[256], c = 0xffffffff;
	for (uint32_t i = 0; i < 256; i++) {
		uint32_t v = i;
		for (int k = 0; k < 8; k++)
			v = v & 1 ? v >> 1 ^ 0x04c11db7 : v >> 1;
		table[i] = v;
	}
	for (uint8_t b : d)
		c = table[(c ^ b) & 0xff] ^ c >> 8;
	return c;
}

static bool map_is_plain(const Bytes &map, const Bytes &data)
{
	return be(map, MAP_COUNT) == 2 && be(map, MAP_BLOCKS + 3, 1) == BLOCK_RAW && be(map, MAP_BLOCKS, 3) == 0
		&& be(map, MAP_BASE) + uint64_t(be(map, MAP_BLOCKS + 4)) == 0
		&& uint64_t(be(map, MAP_SECTORS)) * 512 <= data.size();
}

static Bytes unpack_ndif(const Bytes &map, const Bytes &data)
{
	uint64_t sectors = be(map, MAP_SECTORS), base = be(map, MAP_BASE);
	uint32_t count = be(map, MAP_COUNT);
	if (sectors == 0 || sectors * 512 > MAX_DISK || count > (map.size() - MAP_BLOCKS) / 12)
		throw Failure(DAMAGED);
	Bytes out(sectors * 512);
	for (uint32_t i = 0; i < count; i++) {
		size_t e = MAP_BLOCKS + 12 * i;
		int type = be(map, e + 3, 1);
		if (type == BLOCK_END)
			break;
		uint64_t from = be(map, e, 3), to = i + 1 < count ? be(map, e + 12, 3) : sectors;
		if (from > to || to > sectors)
			throw Failure(DAMAGED);
		if (type == BLOCK_ZERO || from == to)
			continue;
		size_t size = (to - from) * 512;
		Bytes block = part(data, base + be(map, e + 4), be(map, e + 8));
		if (type == BLOCK_ADC)
			block = unpack_adc(block, size);
		else if (type == BLOCK_SHRINKWRAP)
			block = unpack_shrinkwrap(block, size);
		else if (type == BLOCK_KENCODE)
			throw Failure("It was packed with Disk Copy's older \"KenCode\" method, which Beige Box can't unpack yet. "
				"Disk Copy 6 inside the old Mac can open it.");
		else if (type != BLOCK_RAW)
			throw Failure("It was packed with a method Beige Box doesn't know. Disk Copy 6 inside the old Mac may open it.");
		if (block.size() != size)
			throw Failure(DAMAGED);
		memcpy(&out[from * 512], block.data(), size);
	}
	uint32_t crc = be(map, MAP_CRC);
	if (crc != 0 && crc != disk_copy_crc(out))
		throw Failure("The disk inside doesn't match the image's checksum, so the image is probably damaged.");
	return out;
}


/*
 *  Disk Copy 4.2: an 84-byte header, the disk, then its tags
 */

static bool is_disk_copy_42(const Bytes &d)
{
	return d.size() > 84 && d[0] < 64 && d[0x52] == 1 && d[0x53] == 0
		&& be(d, 0x40) != 0 && be(d, 0x40) % 512 == 0 && uint64_t(be(d, 0x40)) + be(d, 0x44) + 84 <= d.size();
}

// The header's checksum isn't tested: emulators write to these images without updating it
static Bytes unpack_42(const Bytes &d)
{
	return part(d, 84, be(d, 0x40));
}


/*
 *  Main program
 */

// Type and creator Disk Copy and ShrinkWrap give their packed images
static bool typed_as_packed(const std::string &path)
{
	uint8_t info[32];
	return getxattr(path.c_str(), XATTR_FINDERINFO_NAME, info, sizeof(info), 0, 0) == 32 && memcmp(info, "rohd", 4) == 0;
}

// d is the start of the file, size the length of all of it. The start of a packed image can look
// like a disk; then the file is shorter than the volume says it is
static bool has_volume(const Bytes &d, uint64_t size)
{
	if (d.size() >= 1054 && d[1024] == 'B' && d[1025] == 'D'
			&& be(d, 1052, 2) * 512ull + uint64_t(be(d, 1042, 2)) * be(d, 1044) > size)
		return false;
	return d.size() >= 1026 && ((d[1024] == 'B' && d[1025] == 'D') || (d[512] == 'P' && d[513] == 'M')
		|| (d[1024] == 0xd2 && d[1025] == 0xd7) || (d[0] == 'E' && d[1] == 'R'));
}

static bool starts_like_volume(const Bytes &d)
{
	return d.size() >= 1026 && d[1024] == 'B' && d[1025] == 'D';
}

// Quick answer for plain disks, which can be large
static bool is_ordinary_disk(const char *path)
{
	if (getxattr(path, XATTR_RESOURCEFORK_NAME, NULL, 0, 0, 0) > 0)
		return false;
	Bytes head(2048);
	FILE *f = fopen(path, "rb");
	if (!f)
		return false;
	head.resize(fread(head.data(), 1, head.size(), f));
	fseeko(f, 0, SEEK_END);
	uint64_t size = ftello(f);
	fclose(f);
	return has_volume(head, size) && !(head[0] < 64 && head[0x52] == 1 && head[0x53] == 0);
}

static const char *image_kind(const char *path)
{
	if (is_ordinary_disk(path))
		return "none";
	Forks f = read_forks(path);
	Bytes map = resource(f.rsrc, "bcem");
	if (!map.empty())
		return map_is_plain(map, f.data) ? "plain" : "convert";
	if (is_disk_copy_42(f.data) || (is_macbinary(read_file(path)) && has_volume(f.data, f.data.size())))
		return "convert";
	if ((typed_as_packed(path) || starts_like_volume(f.data)) && !has_volume(f.data, f.data.size()))
		return "damaged";
	return "none";
}

static Bytes read_at(FILE *f, uint64_t at, size_t size)
{
	Bytes d(size);
	fseeko(f, at, SEEK_SET);
	d.resize(fread(d.data(), 1, size, f));
	return d;
}

// Is there an HFS or MFS volume here? Not the kind that only wraps an HFS+ one
static bool old_volume(FILE *f, uint64_t at)
{
	Bytes v = read_at(f, at + 1024, 512);
	if (v.size() < 512)
		return false;
	return (v[0] == 0xd2 && v[1] == 0xd7)
		|| (v[0] == 'B' && v[1] == 'D' && !(v[124] == 'H' && (v[125] == '+' || v[125] == 'X')));
}

static bool is_old_disk(const char *path)
{
	FILE *f = fopen(path, "rb");
	if (!f)
		throw Failure("The file could not be opened.");
	fseeko(f, 0, SEEK_END);
	const uint64_t size = ftello(f);
	const Bytes end = size >= 512 ? read_at(f, size - 512, 4) : Bytes(), cd = read_at(f, 32769, 5), head = read_at(f, 0, 514);
	bool old = false, other = size < 400 * 1024
		|| (end.size() == 4 && !memcmp(end.data(), "koly", 4))		// Modern .dmg
		|| (cd.size() == 5 && !memcmp(cd.data(), "CD001", 5));		// A CD that macOS reads the PC half of
	if (!other && head.size() == 514 && head[512] == 'P' && head[513] == 'M') {
		uint32_t count = 1;
		for (uint32_t i = 1; i <= count && i <= 64; i++) {
			Bytes p = read_at(f, i * 512ull, 512);
			if (p.size() < 512 || p[0] != 'P' || p[1] != 'M')
				break;
			count = be(p, 4);
			if (memcmp(&p[48], "Apple_HFS", 9) != 0)
				continue;
			if (old_volume(f, be(p, 8) * 512ull))
				old = true;
			else
				other = true;
		}
	} else if (!other)
		old = old_volume(f, 0);
	fclose(f);
	if (other)
		return false;
	if (size > 256 << 20)		// Too big for one of Disk Copy's packed images
		return old;
	const std::string kind = image_kind(path);
	return kind == "convert" || (old && kind != "damaged");
}

int main(int argc, char **argv)
{
	try {
		if (argc == 3 && !strcmp(argv[1], "kind")) {
			puts(image_kind(argv[2]));
			return 0;
		}
		if (argc == 3 && !strcmp(argv[1], "old")) {
			puts(is_old_disk(argv[2]) ? "yes" : "no");
			return 0;
		}
		if (argc == 4 && !strcmp(argv[1], "convert")) {
			Forks f = read_forks(argv[2]);
			Bytes map = resource(f.rsrc, "bcem"), disk;
			if (!resource(f.rsrc, "bcm#").empty())
				throw Failure("It is one part of an image that was split into several files. Disk Copy 6 inside the old Mac "
					"can open it, with all the parts in one folder.");
			if (!map.empty())
				disk = unpack_ndif(map, f.data);
			else if (is_disk_copy_42(f.data))
				disk = unpack_42(f.data);
			else if (has_volume(f.data, f.data.size()))
				disk = f.data;
			else
				throw Failure("Its resource fork is missing. That's where Disk Copy keeps the map of the disk, and it gets lost "
					"when an image is downloaded or copied on its own. Get the image in its original archive "
					"(.sit, .hqx or .bin) and unpack that inside the old Mac.");
			std::string name = argv[2];
			name = name.substr(name.rfind('/') + 1);
			size_t dot = name.rfind('.');
			if (dot != std::string::npos && dot > 0)
				name.resize(dot);
			char tag[16];
			snprintf(tag, sizeof(tag), " %08x", disk_copy_crc(disk));
			std::string path = std::string(argv[3]) + "/" + name + tag + ".dsk";
			struct stat st;
			if (stat(path.c_str(), &st) == 0 && uint64_t(st.st_size) == disk.size()) {
				puts(path.c_str());
				return 0;
			}
			std::string temp = path + "." + std::to_string(getpid()) + ".part";
			FILE *o = fopen(temp.c_str(), "wb");
			bool ok = o && fwrite(disk.data(), 1, disk.size(), o) == disk.size();
			if (o && fclose(o) != 0)
				ok = false;
			if (!ok || rename(temp.c_str(), path.c_str()) != 0) {
				remove(temp.c_str());
				throw Failure("The converted disk could not be saved. Is this Mac's disk full?");
			}
			puts(path.c_str());
			return 0;
		}
		fputs("usage: beigebox-image kind <image> | old <image> | convert <image> <folder>\n", stderr);
		return 2;
	} catch (const std::exception &e) {
		fputs(e.what(), stderr);
		return 1;
	}
}
