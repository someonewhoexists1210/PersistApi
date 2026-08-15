from fastapi import Depends, FastAPI, HTTPException
from contextlib import asynccontextmanager
from collections import Counter
from pydantic import BaseModel, Field, computed_field
from sqlalchemy import create_engine, select, text
from sqlalchemy.dialects.postgresql import insert
import chess
import chess.syzygy
from chess.polyglot import zobrist_hash
import os
from pathlib import Path

from sqlalchemy.orm import Session

from db_setup import bootstrap_database
from database import SOURCE_LABELS, SOURCE_VALUES, positions

DB_URL = os.getenv("DB_URL")
# Ensure SYZYGY_PATH is treated as a Path so we can use the / operator
_S_P = os.getenv("SYZYGY_PATH")
if _S_P is None:
    raise ValueError("SYZYGY_PATH environment variable is not set")

_SYZYGY_PATH = Path(_S_P)
SYZYGY_WDL_PATH = str(_SYZYGY_PATH / "wdl")
SYZYGY_DTZ_PATH = str(_SYZYGY_PATH / "dtz")
SQL_SCHEMA_PATH = Path(__file__).resolve().parent / "sql" / "0001_positions.sql"

engine = create_engine(DB_URL) if DB_URL is not None else None

def open_tablebase(wdl_path: str | None, dtz_path: str | None):
    if wdl_path is None:
        return None

    try:
        tb = chess.syzygy.Tablebase()

        tb.add_directory(wdl_path)
        tb.add_directory(dtz_path) if dtz_path is not None else None
        return tb
    except OSError:
        return None


tablebase = open_tablebase(SYZYGY_WDL_PATH, SYZYGY_DTZ_PATH)

@asynccontextmanager
async def lifespan(app: FastAPI):
    if DB_URL is not None:
        bootstrap_database(DB_URL)

    yield

app = FastAPI(lifespan=lifespan, title="DeepPly Stockfish Worker", version="1.0.0")


def get_db():
    if engine is None:
        raise HTTPException(status_code=500, detail="DB_URL environment variable is not set")
    with Session(engine) as session:
        yield session

class GameData(BaseModel):
    fen: str
    index: int
    move: str
    variations: list[PrimaryVariation] | None = None

class PrimaryVariation(BaseModel):
    evaluation: Evaluation | None = None
    line: str | None = None

class Evaluation(BaseModel):
    cp: int | None = None
    mate: int | None = None

    @computed_field
    @property
    def score(self) -> int:
        if self.cp is not None:
            return self.cp
        if self.mate is not None:                
            return 2**16 - self.mate if self.mate > 0 else -2**16 - self.mate
        raise ValueError("Either cp or mate must be provided")

class EvaluationInput(BaseModel):
    score: int
    cp: int | None = None
    mate: int | None = None

class PrimaryVariationInput(BaseModel):
    evaluation: EvaluationInput
    line: str

class PositionUpsertItem(BaseModel):
    fen: str
    depth: int
    source: str
    primary_variations: list[PrimaryVariationInput] = Field(min_length=2, max_length=2)

class PositionResult(BaseModel):
    position: str
    depth: int | None = None
    source: str | None = None
    hits: int | None = None
    primary_variations: list[PrimaryVariation] | None = None
    evaluation: Evaluation | None = None

class HealthStatus(BaseModel):
    ok: bool
    configured: bool
    detail: str | None = None

class HealthResponse(BaseModel):
    api: HealthStatus
    database: HealthStatus
    ddl: HealthStatus
    syzygy: HealthStatus

def to_signed_bigint(value: int) -> int:
    return value - 2**64 if value >= 2**63 else value

def validate_positions(positions) -> bool:
    for fen in positions:
        try:
            board = chess.Board(fen)
            if not board.is_valid():
                return False
        except ValueError:
            return False
    return True

def convert_to_positions(moves) -> list[str]:
    board = chess.Board()
    positions = []
    for mv in moves:
        move = chess.Move.from_uci(mv)
        board.push(move)
        positions.append(board.fen())
    return positions

def encode_pv_line(line: str) -> bytes:
    encoded = bytearray()
    for move_text in line.split():
        move = chess.Move.from_uci(move_text)
        if move.promotion is None:
            promotion_code = 0
        else:
            promotion_code = {
                chess.QUEEN: 1,
                chess.ROOK: 2,
                chess.BISHOP: 3,
                chess.KNIGHT: 4,
            }[move.promotion]
        encoded_move = move.from_square | (move.to_square << 6) | (promotion_code << 12)
        encoded.extend(encoded_move.to_bytes(2, "big"))
    return bytes(encoded)


def decode_pv_line(encoded_line: bytes) -> str:
    moves: list[str] = []
    for index in range(0, len(encoded_line), 2):
        encoded_move = int.from_bytes(encoded_line[index:index + 2], "big")
        from_square = encoded_move & 0x3F
        to_square = (encoded_move >> 6) & 0x3F
        promotion_code = (encoded_move >> 12) & 0x07
        promotion = {
            1: chess.QUEEN,
            2: chess.ROOK,
            3: chess.BISHOP,
            4: chess.KNIGHT,
        }.get(promotion_code)
        moves.append(chess.Move(from_square=from_square, to_square=to_square, promotion=promotion).uci())
    return " ".join(moves)


def decode_primary_variations(row) -> list[PrimaryVariation]:
    variations: list[PrimaryVariation] = []
    for cp_field, mate_field, line_field in (
        (row["pv1_cp"], row["pv1_mate"], row["pv1_line"]),
        (row["pv2_cp"], row["pv2_mate"], row["pv2_line"]),
    ):
        if not line_field:
            continue
        variations.append(
            PrimaryVariation(
                evaluation=Evaluation(cp=cp_field, mate=mate_field),
                line=decode_pv_line(line_field),
            )
        )
    return variations


def build_primary_variation_payload(variation: PrimaryVariationInput) -> dict:
    return {
        "cp": variation.evaluation.cp,
        "mate": variation.evaluation.mate,
        "line": encode_pv_line(variation.line),
    }


def source_to_db_value(source: str) -> int:
    try:
        return int(SOURCE_VALUES[source])
    except KeyError as error:
        raise HTTPException(status_code=400, detail=f"Invalid source: {source}") from error


@app.get("/health", response_model=HealthResponse)
def health():
    api_status = HealthStatus(ok=True, configured=True)

    database_status = HealthStatus(ok=False, configured=engine is not None)
    if engine is not None:
        try:
            with Session(engine) as session:
                session.execute(select(1)).scalar_one()
            database_status.ok = True
            database_status.detail = "connected"
        except Exception as error:
            database_status.detail = str(error)

    schema_status = HealthStatus(ok=SQL_SCHEMA_PATH.exists(), configured=True)
    if schema_status.ok:
        schema_status.detail = "present"
    else:
        schema_status.detail = f"missing: {SQL_SCHEMA_PATH}"


    syzygy_status = HealthStatus(ok=tablebase is not None, configured=SYZYGY_WDL_PATH is not None)
    if syzygy_status.ok:
        syzygy_status.detail = "loaded"
    elif SYZYGY_WDL_PATH is None:
        syzygy_status.detail = "SYZYGY_WDL_PATH not set"
    else:
        syzygy_status.detail = f"unavailable: {SYZYGY_WDL_PATH}"

    try:
        if tablebase is None:
            syzygy_status.ok = False
            syzygy_status.detail = "tablebase not loaded"
        else:
            wdl = tablebase.probe_wdl(chess.Board("8/8/4k1KP/8/8/8/8/r7 b - - 0 1")) 
            dtz = tablebase.probe_dtz(chess.Board("8/8/4k1KP/8/8/8/8/r7 b - - 0 1"))

            if wdl is not None and dtz is not None and wdl == 2 and dtz == 7:
                syzygy_status.ok = True
                syzygy_status.detail = "tablebase probing successful"
            else:
                syzygy_status.ok = False
                syzygy_status.detail = f"unexpected tablebase probing result: WDL={wdl}, DTZ={dtz}"

    except Exception as error:
        syzygy_status.ok = False
        syzygy_status.detail = f"error probing tablebase: {error}"

    health_response = HealthResponse(
        api=api_status,
        database=database_status,
        ddl=schema_status,
        syzygy=syzygy_status,
    )
    if not all([api_status.ok, database_status.ok, schema_status.ok, syzygy_status.ok]):
        raise HTTPException(status_code=503, detail=health_response.model_dump())

    return health_response

    

def get_tb_line(board: chess.Board, max_plies: int = 10) -> str:
    line = []
    if tablebase is None or len(board.piece_map()) > 5:
        return ""
    
    for _ in range(max_plies):
        if board.is_game_over():
            break

        current_wdl = tablebase.probe_wdl(board)

        best_move = None
        best_dtz = None

        for move in board.legal_moves:
            board.push(move)

            child_wdl = tablebase.probe_wdl(board)
            child_dtz = tablebase.probe_dtz(board)

            board.pop()

            move_wdl = -child_wdl
            move_dtz = -child_dtz

            if move_wdl != current_wdl:
                continue

            if best_move is None:
                best_move = move
                best_dtz = move_dtz
                continue

            if current_wdl > 0:
                if best_dtz is None or move_dtz < best_dtz:
                    best_move = move
                    best_dtz = move_dtz
            elif current_wdl < 0:
                if best_dtz is None or move_dtz > best_dtz:
                    best_move = move
                    best_dtz = move_dtz
            else:
                if best_dtz is None or abs(move_dtz) < abs(best_dtz):
                    best_move = move
                    best_dtz = move_dtz

        if best_move is None:
            break

        line.append(best_move.uci())
        board.push(best_move)

    return " ".join(line)


def get_syzygy_evaluation(board: chess.Board, max_plies: int = 10) -> tuple[Evaluation | None, str]:
    if tablebase is None or len(board.piece_map()) > 5:
        return None, ""
    try:
        wdl = tablebase.probe_wdl(board)
        dtz = tablebase.probe_dtz(board)
    except (chess.syzygy.MissingTableError, ValueError) as e:
        return None, ""

    if wdl > 0:
        cp = 100000
    elif wdl < 0:
        cp = -100000
    else:
        cp = 0

    line = get_tb_line(board, max_plies=max_plies)

    return Evaluation(cp=cp, mate=None), line


@app.post("/positions", response_model=list[GameData], response_model_exclude_none=True)
def filter_positions(game_data: list[GameData], db: Session = Depends(get_db)):
    if not validate_positions([item.fen for item in game_data]):
        raise HTTPException(status_code=400, detail="Invalid position provided")

    poses = [item.fen for item in game_data]
    hashes = [to_signed_bigint(zobrist_hash(chess.Board(position))) for position in poses]
    hash_counts = Counter(hashes)
    rows = db.execute(select(positions).where(positions.c.hash.in_(set(hash_counts)))).mappings().all()
    rows_by_hash = {row["hash"]: row for row in rows}

    for position_hash, count in hash_counts.items():
        if position_hash not in rows_by_hash:
            continue
        db.execute(
            positions.update().where(positions.c.hash == position_hash).values(hits=positions.c.hits + count)
        )
    db.commit()

    for i, (position, position_hash) in enumerate(zip(poses, hashes)):
        board = chess.Board(position)
        row = rows_by_hash.get(position_hash)

        if board.occupied.bit_count() <= 5:
            evaluation, tb_line = get_syzygy_evaluation(board, max_plies=10)
            game_data[i].variations = [
                PrimaryVariation(evaluation=evaluation, line=tb_line),
            ]
            continue

        if row is not None:
            game_data[i].variations = decode_primary_variations(row)

    return game_data


@app.post("/positions/upsert", response_model=dict, response_model_exclude_none=True)
def upsert_positions(game_data: list[PositionUpsertItem], db: Session = Depends(get_db)):
    if not game_data:
        return {"message": "Positions upserted successfully"}

    hashes = []
    try:
        hashes = [to_signed_bigint(zobrist_hash(chess.Board(item.fen))) for item in game_data]
        for i, item in enumerate(game_data):
            if not validate_positions([item.fen]):
                return {"error": f"Invalid position provided: {item.fen}"}


            position_hash = hashes[i]
            pv1, pv2 = item.primary_variations
            statement = insert(positions).values(
                {
                    "hash": position_hash,
                    "depth": item.depth,
                    "source": source_to_db_value(item.source),
                    "hits": 1,
                    "pv1_cp": pv1.evaluation.cp,
                    "pv1_mate": pv1.evaluation.mate,
                    "pv1_line": encode_pv_line(pv1.line),
                    "pv2_cp": pv2.evaluation.cp,
                    "pv2_mate": pv2.evaluation.mate,
                    "pv2_line": encode_pv_line(pv2.line),
                }
            )
            update_columns = {
                "depth": statement.excluded.depth,
                "source": statement.excluded.source,
                "hits": positions.c.hits + 1,
                "pv1_cp": statement.excluded.pv1_cp,
                "pv1_mate": statement.excluded.pv1_mate,
                "pv1_line": statement.excluded.pv1_line,
                "pv2_cp": statement.excluded.pv2_cp,
                "pv2_mate": statement.excluded.pv2_mate,
                "pv2_line": statement.excluded.pv2_line,
            }
            db.execute(statement.on_conflict_do_update(index_elements=[positions.c.hash], set_=update_columns))

        db.commit()
    except Exception as e:
        db.rollback()
        return {"error": f"Database error: {str(e)}"}

    return {"message": "Positions upserted successfully"}
