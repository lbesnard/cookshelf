from cookshelf.db import wal_is_safe


def test_wal_only_on_fixed_sqlite_versions():
    assert all(map(wal_is_safe, [(3, 51, 3), (3, 55, 0), (3, 50, 7), (3, 44, 6)]))
    assert not any(map(wal_is_safe, [(3, 46, 1), (3, 51, 2), (3, 50, 6), (3, 45, 0)]))
