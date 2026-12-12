FROM postgis/postgis:15-3.3-alpine

RUN apk add --no-cache python3 py3-pip py3-psycopg2 py3-yaml py3-requests su-exec \
    && apk add --no-cache --virtual .build-deps build-base python3-dev musl-dev openssl-dev libffi-dev cargo \
    && python3 -m venv --system-site-packages /opt/patroni \
    && /opt/patroni/bin/pip install --no-cache-dir "patroni[etcd3]==4.0.6" \
    && apk del .build-deps \
    && mkdir -p /run/acb-patroni /run/acb-pg-tls \
    && chown postgres:postgres /run/acb-patroni /run/acb-pg-tls

COPY patroni-entrypoint.sh /usr/local/bin/acb-patroni-entrypoint
COPY render-patroni.py /usr/local/bin/acb-render-patroni
COPY post-bootstrap.sh /usr/local/bin/acb-post-bootstrap
RUN chmod 0755 /usr/local/bin/acb-patroni-entrypoint /usr/local/bin/acb-render-patroni /usr/local/bin/acb-post-bootstrap

ENV PATH="/opt/patroni/bin:${PATH}" \
    PGDATA=/var/lib/postgresql/data \
    PYTHONUNBUFFERED=1

ENTRYPOINT ["/usr/local/bin/acb-patroni-entrypoint"]
