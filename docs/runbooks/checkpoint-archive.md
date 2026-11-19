# Checkpoint archive

Before the SDLC tool prunes a regulated lane's checkpoints (PHI or payments), it writes their whole
history to `valxel-platform-checkpoints-<account>` (`tofu/modules/checkpoint-archive`; agentic-sdlc:
`valxel_sdlc/checkpoint_archive.py`). It is the record of what each agent saw at each step of a
feature, kept for audits and investigations.

- **What's there:** `checkpoints/<workspace>/<product>/<thread>/<UTC time>-<sha256 prefix>.jsonl.gz`, one file per
  run: every checkpoint the thread held, with its metadata and pending writes, as the checkpointer
  serialized them. The object's metadata holds the file's SHA-256 and how many checkpoints it has.
- **Who can change it:** no one. Each file is under Object Lock in compliance mode for
  `retention_days` (2190, six years; the tool's `VALXEL_CHECKPOINT_ARCHIVE_RETENTION_DAYS` defaults to
  the same, and the two change together). The tool may only write; the bucket refuses anything not encrypted with
  the platform key, and anything not over TLS.
- **If the tool can't write:** it doesn't prune that lane (its history stays in Postgres) and logs
  `checkpoints not archived, so not pruned`. Fix the cause; the next run archives and prunes. Strict
  mode refuses to start the tool without the bucket while any lane is regulated.

- **Whose it is:** each file is tagged `workspace` and `product` and carries both in its KMS
  encryption context. The bucket refuses a read unless the reader's `valxel-workspace` tag equals
  the file's workspace, admins included, and refuses files without the tag; the tool can only
  write tagged files with both in the context.

## Reading a file

Use a role or SSO permission set tagged `valxel-workspace=<the workspace>` with the
`valxel-platform-checkpoint-reader` policy (module output `reader_policy_arn`). It lists, reads and
decrypts that workspace's files only; another workspace's are refused by the bucket and the key.

```bash
aws s3 cp s3://valxel-platform-checkpoints-<account>/checkpoints/CLN/CLN-FEAT-12/<file> .
sha256sum <file>   # matches the object's x-amz-meta-sha256 and the name's prefix
python -c "import sys; from langgraph.checkpoint.serde.jsonplus import JsonPlusSerializer as S; \
from valxel_sdlc.checkpoint_archive import read; \
[print(r['checkpoint_id'], sorted(r['checkpoint']['channel_values'])) for r in read(open(sys.argv[1],'rb').read(), S())]" <file>
```

Changing the retention later applies to new files only; existing files keep the date they were
written with.
