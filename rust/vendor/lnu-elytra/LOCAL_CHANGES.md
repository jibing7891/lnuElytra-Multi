# lnu-elytra 1.0.0

Source, README and license come from the [published crate](https://crates.io/crates/lnu-elytra/1.0.0)
at commit `b81f6a77d14f31774b56356699cc738e7fdbcaa4`.
The original archive has SHA-256 `1b602e55e14e70e124c8245433d8dc6fd9c29000a48b835cd4f8161686592141`.

On 2026-12-24 the multi-account desktop client added `FClient::save_session`
and `FClient::restore_session` in `src/flutter.rs` and enabled `serde_json` for
the Flutter feature in Cargo.toml. The upstream Flutter wrapper keeps the
client private. The bridge needs access to the original cookie attributes
and the normalized endpoint to restore a session safely. The caller must
encrypt stored data and verify the account with `check_login` after restore.
On the same date `src/method/check_login.rs` was updated to distinguish
HTTP failures and unrecognized pages from the login form before the
desktop client considers a password retry. Sensitive debug and trace
messages were also removed from `src/method/login.rs` and `src/utils.rs`.
Selection logic is unchanged.
