CREATE TABLE answers (
    key TEXT PRIMARY KEY,
    body TEXT NOT NULL,
    kept_at REAL NOT NULL
);

CREATE TABLE pictures (
    key TEXT PRIMARY KEY,
    kind TEXT NOT NULL,
    body BLOB NOT NULL,
    kept_at REAL NOT NULL
);
