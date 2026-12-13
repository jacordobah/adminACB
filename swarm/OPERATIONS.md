# Operaciones en Docker Swarm

`operations-stack.yml` despliega Operaciones como dos servicios DNSRR y una tarea
HAProxy. El puerto 8081 usa el routing mesh de Swarm;
las conexiones TLS terminan en la aplicación, no en HAProxy. HAProxy balancea
Round Robin por conexión, valida CA/SAN y retira instancias si `/health/ready`
no responde correctamente.

## Requisitos

- Imagen de Operaciones construida desde `ACB_admin_operation_lo/Dockerfile` y
  publicada en un registry accesible por todos los nodos.
- Redes overlay externas `acb-net` y `acb-postgres-net`. La segunda debe
  proporcionar acceso a la topologia PostgreSQL administrada fuera de este
  stack. Define `POSTGRES_WRITE_HOST` para el primario y `POSTGRES_READ_HOST`
  para la replica fija; este stack no despliega los nodos de base de datos.
  Consulta [la guia de replicacion](../../DATABASE_REPLICATION.md).
- `ACB_TLS_DIR` externo con `operations.crt`, `operations.key` y `ca.crt`.
- Secretos Swarm `acb_operations_db_password` y `acb_operations_jwt_secret`.
  La contraseña debe corresponder al usuario configurado en la base de datos;
  la clave JWT debe coincidir con los servicios que verifican esos tokens.

El despliegue no crea usuarios ni contraseñas de base de datos automáticamente.
Configura previamente el usuario `acb_operations` (o el valor de
`ACB_OPERATIONS_DB_USER`) con permisos para las migraciones y operaciones
requeridas. No almacenes los secretos en `.env` ni en Git.

Crea los secretos desde archivos protegidos fuera del workspace:

```powershell
docker secret create acb_operations_db_password C:\secure\acb\operations-db-password.txt
docker secret create acb_operations_jwt_secret C:\secure\acb\jwt-secret.txt
```

El puerto publicado usa routing mesh en todos los nodos Swarm, pero los
consumidores no deben depender de una sola IP de nodo. Apunta un balanceador
externo a varios nodos o configura DNS/cliente con las direcciones de varios
nodos activos.

## Construcción y despliegue

Desde `adminACB`:

```powershell
$env:ACB_ADMIN_OPERATION_IMAGE="registry.example.org/acb/operations:latest"
$env:ACB_TLS_DIR="C:\secure\acb-tls"
docker build -f .\ACB_admin_operation_lo\Dockerfile -t $env:ACB_ADMIN_OPERATION_IMAGE .\ACB_admin_operation_lo
docker push $env:ACB_ADMIN_OPERATION_IMAGE
docker stack config -c .\swarm\operations-stack.yml
docker stack deploy -c .\swarm\operations-stack.yml acb-operations
```

`ACB_ADMIN_OPERATION_REPLICAS` controla el número de tareas adicionales de
Operaciones; el servicio base conserva una tarea. Todas las tareas usan la
misma instancia PostgreSQL externa y no replican sus datos. Cada servicio de aplicación
usa `endpoint_mode: dnsrr`; HAProxy tiene una sola tarea y publica 8081 por
`mode: ingress`. El proxy es un punto único de
fallo: si su tarea no está disponible, el servicio pierde entrada hasta que
Swarm la reinicie o reprograme. El routing mesh permite entrar por varios nodos,
pero no replica la tarea HAProxy.

Verifica el despliegue y readiness con `docker stack services acb-operations`,
`docker service ps acb-operations_acb_admin_operation_lb` y los logs de los
servicios del stack. La tarea HAProxy puede ejecutarse en cualquier nodo elegible.
