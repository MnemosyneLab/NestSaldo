-- Native v1 product-access schema from e5e6203, used only for restore testing.
CREATE TABLE liquidity_policies (
    id TEXT PRIMARY KEY NOT NULL,
    household_id TEXT NOT NULL,
    source_kind TEXT NOT NULL CHECK(source_kind IN ('account_value','account_cash','holding')),
    account_id TEXT NOT NULL,
    holding_id TEXT,
    currency TEXT CHECK(currency IS NULL OR currency GLOB '[A-Z][A-Z][A-Z]'),
    access_kind TEXT NOT NULL CHECK(access_kind IN ('on_request','on_date','unknown','excluded')),
    unlock_on TEXT,
    settlement_days INTEGER CHECK(settlement_days IS NULL OR (settlement_days >= 0 AND settlement_days <= 365)),
    day_basis TEXT CHECK(day_basis IS NULL OR day_basis IN ('calendar','weekdays')),
    receipt_on_override TEXT,
    accessible_amount_cap TEXT,
    normal_exit_fee TEXT,
    early_kind TEXT NOT NULL CHECK(early_kind IN ('not_allowed','allowed','unknown')),
    early_settlement_days INTEGER CHECK(early_settlement_days IS NULL OR (early_settlement_days >= 0 AND early_settlement_days <= 365)),
    early_day_basis TEXT CHECK(early_day_basis IS NULL OR early_day_basis IN ('calendar','weekdays')),
    early_fee TEXT,
    early_amount_mode TEXT CHECK(early_amount_mode IS NULL OR early_amount_mode IN ('current_value','fixed_gross')),
    early_gross_amount TEXT,
    confirmed_at TEXT,
    note TEXT,
    revision INTEGER NOT NULL CHECK(revision >= 1),
    created_at TEXT NOT NULL,
    updated_at TEXT NOT NULL,
    CHECK((source_kind = 'account_value' AND holding_id IS NULL AND currency IS NULL) OR (source_kind = 'account_cash' AND holding_id IS NULL AND currency IS NOT NULL) OR (source_kind = 'holding' AND holding_id IS NOT NULL)),
    FOREIGN KEY(household_id) REFERENCES households(id) ON DELETE RESTRICT,
    FOREIGN KEY(account_id) REFERENCES accounts(id) ON DELETE RESTRICT,
    FOREIGN KEY(holding_id) REFERENCES holdings(id) ON DELETE RESTRICT
);
CREATE UNIQUE INDEX ux_liquidity_policies_account_value ON liquidity_policies(account_id) WHERE source_kind = 'account_value';
CREATE UNIQUE INDEX ux_liquidity_policies_account_cash ON liquidity_policies(account_id, currency) WHERE source_kind = 'account_cash';
CREATE UNIQUE INDEX ux_liquidity_policies_holding ON liquidity_policies(holding_id) WHERE source_kind = 'holding';
CREATE TABLE liquidity_reservations (
    id TEXT PRIMARY KEY NOT NULL,
    household_id TEXT NOT NULL,
    source_kind TEXT NOT NULL CHECK(source_kind IN ('account_value','account_cash','holding')),
    account_id TEXT NOT NULL,
    holding_id TEXT,
    currency TEXT NOT NULL CHECK(currency GLOB '[A-Z][A-Z][A-Z]'),
    label TEXT NOT NULL,
    amount TEXT NOT NULL,
    revision INTEGER NOT NULL CHECK(revision >= 1),
    created_at TEXT NOT NULL,
    updated_at TEXT NOT NULL,
    released_at TEXT,
    CHECK((source_kind = 'account_value' AND holding_id IS NULL) OR (source_kind = 'account_cash' AND holding_id IS NULL) OR (source_kind = 'holding' AND holding_id IS NOT NULL)),
    FOREIGN KEY(household_id) REFERENCES households(id) ON DELETE RESTRICT,
    FOREIGN KEY(account_id) REFERENCES accounts(id) ON DELETE RESTRICT,
    FOREIGN KEY(holding_id) REFERENCES holdings(id) ON DELETE RESTRICT
);
CREATE INDEX idx_liquidity_reservations_source ON liquidity_reservations(source_kind, account_id, holding_id, currency);
CREATE TABLE product_operation_reservations (
    operation_id TEXT NOT NULL,
    reservation_id TEXT NOT NULL,
    previous_released_at TEXT,
    resulting_released_at TEXT,
    resulting_revision INTEGER NOT NULL,
    PRIMARY KEY(operation_id, reservation_id),
    FOREIGN KEY(operation_id) REFERENCES product_operations(id) ON DELETE RESTRICT,
    FOREIGN KEY(reservation_id) REFERENCES liquidity_reservations(id) ON DELETE RESTRICT
);
