-- Who owns each Shiden NFT. A burned NFT has no row.
CREATE TABLE IF NOT EXISTS nfts (
  id INTEGER PRIMARY KEY,
  owner TEXT NOT NULL
);
CREATE INDEX IF NOT EXISTS nfts_owner ON nfts (owner);

-- The last block whose transfers are in `nfts`. One row.
CREATE TABLE IF NOT EXISTS cursor (
  id INTEGER PRIMARY KEY CHECK (id = 1),
  block INTEGER NOT NULL
);
