#!/usr/bin/env python3
import os
import pathlib
import sys

import yaml


member = os.environ["PATRONI_MEMBER"]
config_path = pathlib.Path("/etc/acb-patroni/patroni.yml")
runtime_path = pathlib.Path("/run/acb-patroni/patroni.yml")
superuser_password = pathlib.Path(
    "/run/secrets/acb_pg_superuser_password"
).read_text(encoding="utf-8").rstrip("\r\n")
replication_password = pathlib.Path(
    "/run/secrets/acb_pg_replication_password"
).read_text(encoding="utf-8").rstrip("\r\n")

if not superuser_password or not replication_password:
    raise SystemExit("PostgreSQL passwords must not be empty")

config = yaml.safe_load(config_path.read_text(encoding="utf-8"))
config["name"] = member
config["restapi"]["connect_address"] = f"{member}:8008"
config["postgresql"]["connect_address"] = f"{member}:5432"
config["bootstrap"]["users"]["postgres"]["password"] = superuser_password
config["bootstrap"]["users"]["replicator"]["password"] = replication_password
config["postgresql"]["authentication"]["superuser"]["password"] = superuser_password
config["postgresql"]["authentication"]["replication"]["password"] = replication_password
config["postgresql"]["authentication"]["rewind"]["password"] = superuser_password

runtime_path.write_text(yaml.safe_dump(config, sort_keys=False), encoding="utf-8")
runtime_path.chmod(0o600)
