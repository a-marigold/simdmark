# Algorithm

Full description of the algorithm.

There aren't separate stages:\
The main Parser calls the Tokenizer on-the-fly.

SIMD and bit mask manipulations appear only in the Tokenizer.
The current [implementation](https://github.com/a-marigold/simdmark) supports:
1. `x86_64` (`sse4_2`, `avx2`, `avx512bw`, `avx10`).
   > Note:\
   > `avx512` without byte-word extension (`avx512bw`)
   > isn't supported and the parser falls back to `avx2`.
2. `aarch64` (`neon`, `sve`).
3. `risc-v`.
   > Note:\
   > A part of the algorithm requires `zbb` and `zbkb` extensions,
   > and the parser uses software fallbacks for some instructions
   > in case of lack of these extensions
   > (certain instructions are stated in [Tokenization](#tokenization)).
4. Scalar fallback

## Tokenization

### Markdown chars classification

To classify chars in the whole 16-, 32-, or 64-byte chunk,
vector shuffle instruction (like `vpshufb` in AVX) is used.

Two vector shuffles are used:
1. Index mask = low nibbles of the chunk,\
   Lookup table = the low nibble lookup table.
2. Index mask = high nibbles of the chunk,\
   Lookup table = the high nibble lookup table.

Indexes of the tables are considered as nibbles of chars,
and values at the indexes are flags of the char groups.

So, shuffles produce vectors containing group flags that nibbles 
of chunk chars belong to, and to get the flags of the whole chars,
produced nibble flags are combined via bitwise AND.

Example:
```
// Lookup '*' (list bullet), '\n' (LF), and 'j' (unwanted letter)
// Nibbles:
// '-'  low = 0xA, high = 0x2, group flag = 0001
// '\n' low = 0xA, high = 0x1, group flag = 0010
// 'j'  low = 0xA, high = 0x6, unwanted char with no group

low_table[0xA] = 0001 | 0010
high_table[0x2] = 0001 // '-'
high_table[0x1] = 0010 // '\n'
high_table[0x6] = 0000 // 'j'

low_res = low_table[low_nibble('*')] // 0001 | 0010
high_res = high_table[high_nibble('*')] // 0001
low_res & high_res // 0001

low_res = low_table[low_nibble('\n')] // 0001 | 0010
high_res = high_table[high_nibble('\n')] // 0010
low_res & high_res // 0010

low_res = low_table[low_nibble('j')] // 0001 | 0010
high_res = high_table[high_nibble('j')] // 0000
low_res & high_res // 0000 - false-positive result isn't caused!
```

#### The 8 char groups
Vector shuffle instruction looks up only 1 byte of the table 
for each index in the index mask, so amount of 
unique groups is limited by number of bits in 1 byte (maximum 8 groups).

Chars are allocated in groups in such manner so 
they don't collide and don't cause false-positive chars.

The 8 char groups:
- General control chars: 
  + `!`, `#`, `&`, `(`, `)`, `*`
  + `<`, `>`
  + `[`, `]`, `_`
- List bullets: 
  + `-`, `*`, `+`
- Digit list markers:
  + `.`, `)`
- Digits:
  + `0`..`9`
- Whitespaces without new line: 
  + `\t`, `\r`
  + ` ` (space)

### State saved between SIMD-chunks
Usage of it is explained in [Line prefix masks](#line-prefix-masks).

- `PU` (`Prefix_Unclosed`) - Mask with LSB set to 1 if the line prefix mask 
  of the previous chunk is unclosed, 0 otherwise.

  Initialized with 1 at the start of parsing (i.e, Tokenizer assumes 
  the first chunk in the markdown input starts with a line prefix).

### Line prefix masks
> Notes:
> - Left bits - LSB (Least Significant), Right bits - MSB (Most Significant).
> - Operator `<<` shifts to MSB (to the right).
> - `_` = `0` in bit masks.
> - Char `N` - New line (`\n`).

A line prefix is everything between a new line char (`\n`)
and the first char of the line that is not a digit, 
a blockquote char (`>`), a list bullet or a digit list delimiter.

Using a mask with line prefixes, the algorithm derives:
1. `Container_Chars` mask, consisting of Blockquotes,
   starts of Digit list items, List bullets and List delimiters.
   - Blockquotes and List items are guaranteed 
     to be at the line start or inside another list or blockquote.
   - List bullets and List delimiters have a space after them.
   - Digit length **is not checked**. In markdown,
     digit lists cannot have more than 9 digits before
     the delimiter. It's too expensive to check in
     Tokenizer, so this is done in the main parser.
2. `Prefix_Ends`, i.e, mask of the first chars of each line
   that isn't a whitespace and doesn't belong to `Container_Chars`.
   Used to find, e.g, start of heading (`#`).

Example:
```
>> 1. - 16) # abcN> 1. * 12 . > ) - NNN 17 (First chunk)
3. > # foo  bar   baz   qux    abc        N (Second chunk)

The first char after line prefix
             |                   Not a
             |       Not a    blockquote
   Valid     | digit list \     |
line prefix  |__ __ __ __\ \   /  Valid list, ends in chunk 2
     |       |            | | |         |
>> 1. - 16) # abcN> 1. * 12 . > ) - NNN 17

// Line prefix:
1111111111111_____1111111_______________11

// Container chars:
11_11_1_1_1_______1_11_1________________1_

// Prefix ends:
____________1____________1________________
```

#### Filtered list digits mask
```
>> 1. - 16) # abcN> 1. * 12 . > ) - NNN 17
__1__1_1___1_1_____1__1_1__1_1_1_1_1___1__ W (Whitespaces no new lines)
_________________1__________________111___ N (New lines)
___1____11__________1____11_____________11 D (Digits)
____1_____1__________1______1___1_________ M (digit list Markers)
__1__1_1___1_1_____1__1_1__1_1_1_1_1___1__ WF = W >> 1 (Chars Followed by Whitespace)
____1____1___________1____1___1_________________ DS = D & (D << 1) (Digit_Starts)
_____1_____1__________1_____1____1______________ DE = D + DS       (Digit_Ends)
_____1_____1__________1_____1___________________ DM = M & DE & WF  (Digit_Markers)
```
Now there is `DM` (`Digit_Markers`) - mask of digit list
markers preceded by digits and followed by whitespaces.

To filter out Digits not ending at markers of `Digit_Markers` mask, 
different CPU architectures provide different ways.

1. `x86_64` - `pext` and `pdep`.\
    If a `Digit_Markers` bit is set to 1 (bit of digit end isn't filtered out), 
    `pext` gathers that 1 into `Extracted` mask starting from the LSB.
    If it's set to 0 (bit of digit end is filtered out), gathers 0.

    Then `pdep` moves this 1 or 0 to a bit of `Filtered_Starts`,
    and if it's 0, the bit of start also becomes filtered out.

    > Note:\
    > Pseudo-intel-asm is used.
    > - `pext dest, src1, src2`
    > - `pdep dest, src1, src2`

    ```
    N>> 1) - 16. # abc>> 1. * 16. 123  N # abc - NNN
    ____1____1___________1____1___1_________________ DS (Digit_Starts)
    _____1_____1__________1_____1____1______________ DE (Digit_Ends)
    _____1_____1__________1_____1___________________ DM (Digit_Markers)
    _____1_____1__________1_____1___________________ X  = pext X, DE, DM  (Extracted)
    ____1____1___________1____1_____________________ FS = pdep FDS, DS, X (Filtered_Starts)
    ____1____11__________1____11____________________ FD = DM - FS         (Filtered_Digits)
    ```
2. `aarch64` - `rbit`.\
    Bit-reverse (`rbit`)
3. `risc-v` - `brev8` and `rev8`.\
   Logic is identical to `aarch64`, but instead of 
   a single `rbit`, two instructions are used:
   1. Bit Reverse in each byte of mask (`brev`)
   2. Byte Reverse of the whole mask (`rev8`).

#### All Container chars mask
```
N>> 1) - 16. # abc>> 1. * 16. 123  N # abc - NNN
___1__1_1___1_1_____1__1_1___1_1____1_1___1_1___ W (Whitespaces without new lines)
1__________________________________1_________111 N (New lines)
____1____11__________1____11____________________ FD (Filtered_Digits)
_11_______________11____________________________ Q (block Quotes)
_______1________________1__________________1____ B (list Bullets)
__1__1_1___1_1_____1__1_1___1_1____1_1___1_1____ WF (Chars followed by a whitespace)
_______1________________1__________________1____ BW = B & WF
_11_11_1_111______11_11_1_111______________1____ C  = FD | Q | BW   (all Container chars)
```

#### Prefix mask
```   
N>> 1) - 16. # abc>> 1. * 16. # abcN # abc - NNN
_11_11_1_111______11_11_1_111______________1____ C (all Container chars)
___1__1_1___1_1_____1__1_1___1_1____1_1___1_1___ W (Whitespaces without new lines)
1__________________________________1_________111 N (New lines)
_111111111111_1___111111_11111_1____1_1___111___ CW = C | W
_1__________________________________1_________11 LS = N << 1   (Line_Starts)
_____________11___111111111111_1_____11___111_11 PE = CW + LS  (Prefix_Ends)
_____________1_______________________1________11 PE = PE & ~CW // filter out CW from PE
_111111111111_______________________1___________ P  = PE - LS  (Prefix)
```

## Parsing of tokens


```
  | >> 16. a1. . 123 ) ) |
 0|____11___1____111_____| D
 1|______1___1_1_____1_1_| DL = DL & WF
 1|_____111____1___11____| RD = rbit RD, D (Reversed_Digits)
 1|_1_1_____1_1___1______| RDL = rbit RD, D (Reversed_Delimiters)
 1|__1_1_____1_1___1_____| RDL1 = RDL << 1
 1|__1_1111__1__1____1___| RFD = RD + RDL1 (Reversed_Filtered_Digits)
 2|____________1___11____| RFD = RD & ~RFD
 1|____11___1____________| FD = rbit FD, RFD (Filtered_Digits)
 3|____1____1____________| FS = FD & ~(FD << 1) (Filtered_Starts)
=11
```

```
  | >> 16. a1. . 123 ) ) |
 0|____11___1____111_____| D
 3|____1____1____1_______| S = D & ~(D << 1)
 1|______1___1______1____| E = D + S
 2|______1___1___________| DL = DL & E & WF
 1|11_                   | X = pext X, DL, E
 1|____1____1____________| FS = pdep FS, X, S
 1|____11___1____________| FD = DL - FS 
=9
```

```
  |N>> 1) - 16. # abc>> 1. * 16. # abcN # abc - NNN|
  |_11_11_1_111______11_11_1_111______________1____| C (Container_Chars)
  |____1____1___________1____1_____________________| DS (Digit_Starts)
  |_11__1_1___1______11__1_1___1______________1____| CC (Control_Container_Chars)
  |___1__1_1___1_1_____1__1_1___1_1____1_1___1_1___| W (Whitespaces without new lines)
  |1__________________________________1_________111| N (New lines)
 1|_111111111111_1___111111_11111_1____1_1___111___| CW = C | W
 1|_1__________________________________1_________11| LS = N << 1   (Line_Starts)
 1|_____________11___111111111111_1_____11___111_11| PE = CW + LS  (Prefix_Ends)
 2|_____________1_______________________1________11| PE = PE & ~CW
 1|_111111111111_______________________1___________| P = PE - LS  (Prefix)
 2|_11_11_1_1_1____________________________________| FC = P & (CC | DS)
=8
```

```
  |N>> 1) - 16. # abc>> 1. * 16. # abcN # abc - NNN|
  |_11_11_1_111______11_11_1_111______________1____| C (Container_Chars)
  |____1____1___________1____1_____________________| DS (Digit_Starts)
  |_11__1_1___1______11__1_1___1______________1____| CC (Control_Container_Chars)
  |___1__1_1___1_1_____1__1_1___1_1____1_1___1_1___| W (Whitespaces without new lines)
  |1__________________________________1_________111| N (New lines)
 1|_111111111111_1___111111_11111_1____1_1___111___| CW = C | W
 1|_1__________________________________1_________11| LS = N << 1   (Line_Starts)
 1|_____________11___111111111111_1_____11___111_11| PEF = CW + LS  (Prefix_Ends_Filter)
 2|_____________1_______________________1________11| PE = PEF & ~CW
 3|_11_11_1_1_1______11_11_1_1_1______________1____| FC = (CC | DS) & ~PEF
=8 (7 with `andn` or `bic`)
```









State.Prefix_Unclosed = 1
State.Ended_With_Digit = 1




PU = ED ? PU & VTD : PU

PU &= ~ED | VTD

```
  |>>> 1) - 16. # abc>> 1. * 16. 123. N # . abc) - NNN|
  |____1____11__________1____11__111__________________| D (Digits)
  |_____1_____1__________1_____1____1_____1____1______| DL (Delimiters)
 1|1111_1111__1111111111_1111__11___111111111111111111| ND = ~D
 1|_                                                  | TC = ctz(ND)
 2|_                                                  | VTD = (DL >> TC) & 1
 3|___________________________________________________| PU = PU & (~ED | VTD)
```


```
  |>>> 1) - 16. # abc>> 1. * 16. 123. N # . abc) - NNN|
  |____1____11__________1____11__111__________________| D (Digits)
  |_____1_____1__________1_____1____1_____1____1______| DL (Delimiters)
 1|1111_1111__1111111111_1111__11___111111111111111111| ND = ~D (Non_Digits)
 2|1__________________________________________________| FND = ND & -ND (First_Non_Digit)
 2|___________________________________________________| FDL = (DL & FND) != 0
 1|___________________________________________________| (ED & VTD) & PU
```
