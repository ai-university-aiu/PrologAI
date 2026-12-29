% assemble.pl - Layer 91: Grid Assembly, Concatenation, and Composition (as_* prefix).
% Provides 14 predicates for joining grids horizontally and vertically, assembling
% grids from 2D matrices of sub-grids, downscaling, adding borders, centering,
% extracting quadrants, mirror-concatenation, column/row interleaving,
% unconditional paste, mask-based fill, and crop-or-pad to a target size.
:- module(assemble, [
    assemble_hcat/2,
    assemble_vcat/2,
    assemble_grid_of/2,
    assemble_downscale/3,
    assemble_border/4,
    assemble_center_in/5,
    assemble_quarter/3,
    assemble_flip_h_cat/2,
    assemble_flip_v_cat/2,
    assemble_zip_h/3,
    assemble_zip_v/3,
    assemble_paste/5,
    assemble_mask_fill/4,
    assemble_crop_to/5
]).
% Import list utilities; length/2, msort/2, between/3 are built-ins, not imported.
:- use_module(library(lists), [nth0/3, numlist/3, append/2, append/3, reverse/2, last/2]).
% Import higher-order utilities.
:- use_module(library(apply), [maplist/2, maplist/3, maplist/4, include/3]).

% assemble_make_row_: build a row of N copies of Val.
assemble_make_row_(N, Val, Row) :-
% Create an N-element unbound list.
    length(Row, N),
% Unify every element with Val.
    maplist(=(Val), Row).

% assemble_make_grid_: build a grid of N rows each equal to Row.
assemble_make_grid_(N, Row, Grid) :-
% Create an N-element unbound list.
    length(Grid, N),
% Unify every element with Row.
    maplist(=(Row), Grid).

% assemble_zip_lists_: interleave two lists element by element.
assemble_zip_lists_([], [], []).
assemble_zip_lists_([A|As], [B|Bs], [A, B|Rest]) :-
% Recurse on the tails.
    assemble_zip_lists_(As, Bs, Rest).

% assemble_crop_: extract the sub-grid from (R0,C0) to (R1,C1) inclusive.
assemble_crop_(Grid, R0, C0, R1, C1, Sub) :-
% Build the inclusive list of row indices.
    numlist(R0, R1, RowIdxs),
% Build the inclusive list of column indices.
    numlist(C0, C1, ColIdxs),
% For each row index, extract the column slice.
    maplist({Grid,ColIdxs}/[R, Row]>>(
        nth0(R, Grid, GRow),
        maplist({GRow}/[C, V]>>(nth0(C, GRow, V)), ColIdxs, Row)
    ), RowIdxs, Sub).

% assemble_qbounds_: row and column bounds for the four quadrants of an NR x NC grid.
% Q is one of: tl (top-left), tr (top-right), bl (bottom-left), br (bottom-right).
% HR = NR // 2, HC = NC // 2.
assemble_qbounds_(tl, HR, HC, _NR, _NC, 0,  R1, 0,  C1) :- R1 is HR - 1, C1 is HC - 1.
assemble_qbounds_(tr, HR, HC, _NR, NC,  0,  R1, HC, C1) :- R1 is HR - 1, C1 is NC - 1.
assemble_qbounds_(bl, HR, HC, NR,  _NC, HR, R1, 0,  C1) :- R1 is NR - 1, C1 is HC - 1.
assemble_qbounds_(br, HR, HC, NR,  NC,  HR, R1, HC, C1) :- R1 is NR - 1, C1 is NC - 1.

% assemble_paste_row_: paste SubRow into BaseRow starting at column SC.
% Cells inside the sub-row range are taken from SubRow; others from BaseRow.
assemble_paste_row_(BaseRow, SubRow, SC, ResultRow) :-
% Count base row width.
    length(BaseRow, NC),
% Count sub row width.
    length(SubRow, SNC),
% Build column index list.
    NC1 is NC - 1,
    numlist(0, NC1, ColIdxs),
% For each column, take from SubRow if in range, else from BaseRow.
    maplist({BaseRow,SubRow,SC,SNC}/[CI, V]>>(
        SI is CI - SC,
        (SI >= 0, SI < SNC ->
            nth0(SI, SubRow, V)
        ;
            nth0(CI, BaseRow, V)
        )
    ), ColIdxs, ResultRow).

% assemble_majority_: most common value in a non-empty list.
% Uses count per unique value then picks the highest count.
assemble_majority_(List, Val) :-
% Get sorted unique values.
    sort(List, Uniq),
% Pair each unique value with its occurrence count.
    maplist({List}/[U, Cnt-U]>>(
        include(==(U), List, Ms),
        length(Ms, Cnt)
    ), Uniq, Keyed),
% Sort pairs ascending by count; the last has the highest count.
    msort(Keyed, Sorted),
    last(Sorted, _-Val).

% assemble_hcat(+Grids, -Combined): horizontally concatenate a list of same-height grids.
% Each grid contributes its rows side by side. Grids must all have the same row count.
assemble_hcat([SingleGrid], SingleGrid) :- !.
assemble_hcat(Grids, Combined) :-
% Get row count from first grid.
    Grids = [G|_],
    length(G, NR),
% Build 0-indexed row list.
    NR1 is NR - 1,
    numlist(0, NR1, RowIdxs),
% For each row index, collect that row from every grid and append all rows.
    maplist({Grids}/[I, CombRow]>>(
        maplist({I}/[Grid, Row]>>(nth0(I, Grid, Row)), Grids, Rows),
        append(Rows, CombRow)
    ), RowIdxs, Combined).

% assemble_vcat(+Grids, -Combined): vertically stack a list of same-width grids.
% A grid is a list of rows, so stacking is list concatenation.
assemble_vcat(Grids, Combined) :-
% Concatenate all row lists in sequence.
    append(Grids, Combined).

% assemble_grid_of(+Matrix, -Combined): assemble from a 2D list of grids.
% Matrix is a list of rows; each row is a list of grids with the same height.
% All rows must produce strips of the same total width.
assemble_grid_of(Matrix, Combined) :-
% Horizontally join each row of grids into a horizontal strip.
    maplist(assemble_hcat, Matrix, HRows),
% Vertically stack all horizontal strips.
    assemble_vcat(HRows, Combined).

% assemble_downscale(+Grid, +K, -Small): reduce each K x K non-overlapping block to one cell.
% The cell value is the most common value in the block (majority vote).
% Grid dimensions must be divisible by K in both directions.
assemble_downscale(Grid, K, Small) :-
% Count rows and compute output row count.
    length(Grid, NR),
    NR2 is NR // K,
% Count columns and compute output column count.
    Grid = [FirstRow|_],
    length(FirstRow, NC),
    NC2 is NC // K,
% Build output row and column index lists.
    Rlast is NR2 - 1,
    numlist(0, Rlast, RowIdxs),
    Clast is NC2 - 1,
    numlist(0, Clast, ColIdxs),
% For each output cell (I,J), gather the K x K block and take majority value.
    maplist({Grid,K,ColIdxs}/[I, SmallRow]>>(
        maplist({Grid,K,I}/[J, Val]>>(
            R0 is I * K, R1 is R0 + K - 1,
            C0 is J * K, C1 is C0 + K - 1,
            findall(V, (
                between(R0, R1, R),
                between(C0, C1, C),
                nth0(R, Grid, GRow),
                nth0(C, GRow, V)
            ), Cells),
            assemble_majority_(Cells, Val)
        ), ColIdxs, SmallRow)
    ), RowIdxs, Small).

% assemble_border(+Grid, +W, +Color, -Framed): surround Grid with a W-cell wide frame of Color.
% The output has NR + 2*W rows and NC + 2*W columns.
assemble_border(Grid, W, Color, Framed) :-
% Compute original grid dimensions.
    length(Grid, NR),
    Grid = [GRow|_],
    length(GRow, NC),
% Compute framed grid dimensions.
    NR2 is NR + 2 * W,
    NC2 is NC + 2 * W,
% Build a full-Color grid of the framed size.
    assemble_make_row_(NC2, Color, ColorRow),
    assemble_make_grid_(NR2, ColorRow, ColorGrid),
% Paste the original grid at offset (W, W) into the Color grid.
    assemble_paste(ColorGrid, Grid, W, W, Framed).

% assemble_center_in(+Grid, +NR, +NC, +Bg, -Result): embed Grid centered in an NR x NC canvas.
% The canvas is initially filled with Bg. If Grid is larger than the canvas,
% only the top-left portion visible within NR x NC is shown.
assemble_center_in(Grid, NR, NC, Bg, Result) :-
% Get grid dimensions.
    length(Grid, GNR),
    Grid = [GRow|_],
    length(GRow, GNC),
% Compute start position (integer floor of centering offset).
    SR is (NR - GNR) // 2,
    SC is (NC - GNC) // 2,
% Build background canvas.
    assemble_make_row_(NC, Bg, BgRow),
    assemble_make_grid_(NR, BgRow, BgGrid),
% Paste Grid at the computed center offset.
    assemble_paste(BgGrid, Grid, SR, SC, Result).

% assemble_quarter(+Grid, +Q, -Sub): extract named quadrant Q from Grid.
% Q is one of: tl (top-left), tr (top-right), bl (bottom-left), br (bottom-right).
% Each quadrant spans half the rows and half the columns (floor division).
assemble_quarter(Grid, Q, Sub) :-
% Get grid dimensions.
    length(Grid, NR),
    Grid = [FirstRow|_],
    length(FirstRow, NC),
% Compute half-dimensions.
    HR is NR // 2,
    HC is NC // 2,
% Resolve row and column bounds for quadrant Q.
    assemble_qbounds_(Q, HR, HC, NR, NC, R0, R1, C0, C1),
% Extract the quadrant sub-grid.
    assemble_crop_(Grid, R0, C0, R1, C1, Sub).

% assemble_flip_h_cat(+Grid, -Combined): concatenate Grid with its horizontal (left-right) mirror.
% The result has the same row count but twice the column count.
assemble_flip_h_cat(Grid, Combined) :-
% Reverse each row to produce the left-right mirror.
    maplist([Row, Rev]>>(reverse(Row, Rev)), Grid, Mirrored),
% Place Grid on the left and its mirror on the right.
    assemble_hcat([Grid, Mirrored], Combined).

% assemble_flip_v_cat(+Grid, -Combined): stack Grid with its vertical (top-bottom) mirror.
% The result has twice the row count and the same column count.
assemble_flip_v_cat(Grid, Combined) :-
% Reverse the list of rows to produce the top-bottom mirror.
    reverse(Grid, Mirrored),
% Place Grid on top and its mirror below.
    assemble_vcat([Grid, Mirrored], Combined).

% assemble_zip_h(+G1, +G2, -Combined): interleave columns from two same-size grids.
% For each row, columns alternate: G1[R][0], G2[R][0], G1[R][1], G2[R][1], ...
% Combined has the same row count and twice the column count.
assemble_zip_h(G1, G2, Combined) :-
% For corresponding row pairs, interleave the column values.
    maplist([R1, R2, CombRow]>>(assemble_zip_lists_(R1, R2, CombRow)), G1, G2, Combined).

% assemble_zip_v(+G1, +G2, -Combined): interleave rows from two same-size grids.
% Rows alternate: G1[0], G2[0], G1[1], G2[1], ...
% Combined has twice the row count and the same column count.
assemble_zip_v(G1, G2, Combined) :-
% Interleave the row lists directly.
    assemble_zip_lists_(G1, G2, Combined).

% assemble_paste(+Base, +Sub, +SR, +SC, -Result): paste Sub into Base starting at row SR, col SC.
% Cells within Sub's bounds unconditionally overwrite Base; others are kept.
% Sub may extend beyond Base boundaries; out-of-bounds sub cells are ignored.
assemble_paste(Base, Sub, SR, SC, Result) :-
% Count base grid rows.
    length(Base, NR),
% Count sub grid rows.
    length(Sub, SNR),
% Build row index list.
    NR1 is NR - 1,
    numlist(0, NR1, RowIdxs),
% For each base row, either paste the corresponding sub row or copy the base row.
    maplist({Base,Sub,SR,SC,SNR}/[RI, ResultRow]>>(
        nth0(RI, Base, BaseRow),
        SI is RI - SR,
        (SI >= 0, SI < SNR ->
            nth0(SI, Sub, SubRow),
            assemble_paste_row_(BaseRow, SubRow, SC, ResultRow)
        ;
            ResultRow = BaseRow
        )
    ), RowIdxs, Result).

% assemble_mask_fill(+Grid, +Mask, +Fill, -Result): replace Grid cells with Fill where Mask is non-zero.
% Grid, Mask, and Result all have the same dimensions.
assemble_mask_fill(Grid, Mask, Fill, Result) :-
% Process corresponding row pairs from Grid and Mask.
    maplist({Fill}/[GRow, MRow, RRow]>>(
        maplist({Fill}/[GV, MV, RV]>>(
            (MV \= 0 -> RV = Fill ; RV = GV)
        ), GRow, MRow, RRow)
    ), Grid, Mask, Result).

% assemble_crop_to(+Grid, +NR, +NC, +Bg, -Result): crop or pad Grid to exactly NR rows and NC cols.
% Rows and columns beyond the input Grid are filled with Bg.
% Input rows and columns beyond NR or NC are discarded.
assemble_crop_to(Grid, NR, NC, Bg, Result) :-
% Count input grid rows.
    length(Grid, GNR),
% Count input grid columns (from first row, or 0 if empty).
    (Grid = [GR|_] -> length(GR, GNC) ; GNC = 0),
% Rows and cols to copy from Grid (the minimum of input and target).
    TR is min(GNR, NR),
    TC is min(GNC, NC),
% Build output row and column index lists.
    NR1 is NR - 1,
    numlist(0, NR1, RowIdxs),
    NC1 is NC - 1,
    numlist(0, NC1, ColIdxs),
% For each output cell, copy from Grid or use Bg.
    maplist({Grid,Bg,TR,TC,ColIdxs}/[RI, Row]>>(
        maplist({Grid,Bg,TR,TC,RI}/[CI, V]>>(
            (RI < TR, CI < TC ->
                nth0(RI, Grid, GRow),
                nth0(CI, GRow, V)
            ;
                V = Bg
            )
        ), ColIdxs, Row)
    ), RowIdxs, Result).
