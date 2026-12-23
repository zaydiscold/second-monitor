"""Report ratios from the printed judge rows. Precision is limited by rounding."""
import math
import sys

data = {}
for line in open(sys.argv[1]):
    fields = line.split()
    if len(fields) > 1 and fields[1] == 'tiles':
        shape = fields[0]
        data[shape] = {}
    if len(fields) == 7 and fields[1] == 'apple':
        pic, *fields = fields
        data[shape][pic] = {}
    if len(fields) == 6 and fields[0] in ('apple', 'libdeflate1', 'libdeflate6', 'tiles.dylib',
                                          'twin.dylib', 'std1.dylib', 'std6.dylib'):
        data[shape][pic][fields[0]] = list(map(float, fields[1:]))
assert len(data) == 2
for shape, pictures in data.items():
    assert len(pictures) == 9
    print(shape, 'ratios use rounded rows, higher favors tiles except for totals')
    for other in next(iter(pictures.values())):
        if other == 'tiles.dylib':
            continue
        ratios = [[p[other][i]/p['tiles.dylib'][i] for p in pictures.values()] for i in (0, 3, 4)]
        def mean(row):
            return math.exp(sum(map(math.log, row))/len(row))
        print(f'{other:12} CPU {mean(ratios[0]):.4f}  bytes {mean(ratios[1]):.4f}  instructions {mean(ratios[2]):.4f}',
              'wins', *[sum(r > 1 for r in row) for row in ratios])
        if other == 'libdeflate1':
            print('minimum CPU ratio', min(zip(ratios[0], pictures)))
    for name in ('apple','libdeflate1','tiles.dylib'):
        print('sum of picture means', name, int(sum(p[name][3] for p in pictures.values())))
    for name, p in pictures.items():
        assert p['tiles.dylib'][3] == p['twin.dylib'][3]
        print(f"{name:10} libdeflate1/tiles time {p['libdeflate1'][0]/p['tiles.dylib'][0]:.3f}  tiles/apple bytes {p['tiles.dylib'][3]/p['apple'][3]:.3f}")
