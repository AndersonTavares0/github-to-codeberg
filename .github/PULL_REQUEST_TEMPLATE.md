## Summary

Describe the change and the problem it addresses.

## Checks

- [ ] `bash -n` on `init.sh`, `migrate.sh`, and `tests/run.sh`, one file per command
- [ ] `python3 -I -m py_compile lib/metadata.py tests/test_metadata.py`
- [ ] `shellcheck -x -S warning init.sh migrate.sh tests/run.sh`
- [ ] `bash tests/run.sh` (includes Python unit tests)
- [ ] I removed credentials and private repository data from this change.

## Related issue

Link an issue if applicable.
