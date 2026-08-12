from enum import IntEnum

from sqlalchemy import BigInteger, Column, Integer, LargeBinary, MetaData, SmallInteger, Table

metadata = MetaData()


class PositionSource(IntEnum):
    USER = 1
    LICHESS = 2
    OTHER = 3


positions = Table(
    "positions",
    metadata,
    Column("hash", BigInteger, primary_key=True),
    Column("depth", SmallInteger, nullable=False),
    Column("source", SmallInteger, nullable=False),
    Column("hits", Integer, nullable=False, server_default="0"),
    Column("pv1_cp", SmallInteger),
    Column("pv1_mate", SmallInteger),
    Column("pv1_line", LargeBinary, nullable=False),
    Column("pv2_cp", SmallInteger),
    Column("pv2_mate", SmallInteger),
    Column("pv2_line", LargeBinary, nullable=False),
)


SOURCE_LABELS = {
    PositionSource.USER: "user",
    PositionSource.LICHESS: "lichess",
    PositionSource.OTHER: "other",
}


SOURCE_VALUES = {label: source for source, label in SOURCE_LABELS.items()}