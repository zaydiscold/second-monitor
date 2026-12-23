"""Finite arithmetic checks for the formulas in tiles/parse.blood, independent of the compiler."""
# RFC 1951 section 3.2.5, in increasing symbol order.
length_base = [3,4,5,6,7,8,9,10,11,13,15,17,19,23,27,31,35,43,51,59,67,83,99,115,131,163,195,227,258]
distance_base = [1,2,3,4,5,7,9,13,17,25,33,49,65,97,129,193,257,385,513,769,1025,
                 1537,2049,3073,4097,6145,8193,12289,16385,24577]
for length in range(3, 259):
    x = length - 3
    width = 0 if x < 8 or length == 258 else x.bit_length() - 3
    code = 28 if length == 258 else (width << 2) + (x >> width)
    assert width == (0 if code < 8 or code == 28 else (code >> 2) - 1)
    assert length_base[code] + (x & ((1 << width) - 1)) == length
for distance in range(4, 32769, 4):
    d = distance - 1
    width = d.bit_length() - 2
    code = (width << 1) + (d >> width)
    assert width == (0 if code < 4 else (code >> 1) - 1)
    assert distance_base[code] + (d & ((1 << width) - 1)) == distance
# The remainder always falls into a previously proved case.
tokens = [0] * 262145
for size in range(3, len(tokens)):
    take = size if size <= 258 else size - 3 if size < 261 else 258
    assert 3 <= take <= 258 and size - take not in (1, 2)
    tokens[size] = 1 + tokens[size - take]
    assert size == 3 or 4 * tokens[size] <= size
print("RFC bases recover 256 lengths and 8192 aligned distances. Split and token bound hold for 3..262144 (3 only as a tail).")
