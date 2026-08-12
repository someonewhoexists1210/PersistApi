# Storage and lookup design

The API accepts a list of FEN strings, validates each entry, converts every legal board to a Zobrist hash, and does a bulk lookup against the `positions` table. Missing rows are returned in the same order as the input without analysis fields.

For positions with five pieces or fewer, the API can also consult local Syzygy tablebases when `SYZYGY_PATH` is set. That branch returns an exact endgame evaluation derived from `wdl` and `dtz`, and it is applied whether or not the position exists in the main analysis table.

The database layout is intentionally compact for large-scale lookup:

- `hash bigint primary key`: 64-bit Zobrist hash, indexed by the primary key.
- `depth smallint`: engine search depth.
- `source smallint`: `1 = user`, `2 = lichess`, `3 = other`.
- `hits integer`: counter for how often the position has been seen.
- `pv1_*` and `pv2_*`: two primary variations per row, each storing centipawn or mate eval plus a packed binary move line.

Syzygy tablebases are not stored in PostgreSQL here. They are loaded from the filesystem via `SYZYGY_PATH` so the main table stays focused on analysis rows and lookup remains fast.

The move line is stored as packed binary UCI moves instead of text, which keeps the row size small enough for hundreds of millions of positions while still allowing the API to decode the exact line on read.
