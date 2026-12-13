# Alta disponibilidad de bases de datos

El Compose habitual (`docker compose up`) sigue siendo para desarrollo local y
usa una instancia de MySQL y una de PostgreSQL. Para HA, los clústeres se
despliegan por separado en Docker Swarm y las aplicaciones se conectan mediante
sus routers en redes overlay attachable.

En desarrollo local, `ACB_POSTGRES_PORT` cambia el puerto publicado de
PostgreSQL (por defecto `5432`) si ya está ocupado en el host.

## Topología y límites

- MySQL usa InnoDB Cluster con MySQL Router; PostgreSQL usa Patroni, etcd y
  Pgpool-II. Cada topología tiene tres miembros distribuidos en tres nodos con
  volúmenes locales distintos.
- MySQL y PostgreSQL tienen tres miembros definidos explícitamente en sus
  stacks. Esta topología fija no se escala cambiando una variable o el número
  de tareas; para cambiarla se requiere un procedimiento específico del motor.
- Las escrituras van al primario. Pgpool distribuye consultas elegibles entre
  réplicas; MySQL usa el endpoint Router de solo lectura y las aplicaciones lo
  seleccionan para transacciones `@Transactional(readOnly=true)`. Estas
  lecturas son eventualmente consistentes y no garantizan read-after-write.
- La replicación asíncrona puede perder escrituras recientes tras una caída.
  La pérdida de quorum no autoriza a forzar un nuevo clúster.

## Despliegue

1. Prepara tres nodos Linux de Swarm. Sigue las instrucciones específicas de
   cada motor para etiquetas, redes, imágenes, certificados TLS y secretos:
   [MySQL InnoDB Cluster](./swarm/mysql/README.md) y
   [PostgreSQL Patroni/Pgpool](./swarm/postgres/OPERATIONS.md).
   El inventario TLS compartido incluye los SAN de cada miembro. Para renovar
   certificados locales sin sobrescribir material previo, usa el procedimiento
   de salida versionada en [despliegue de MongoDB](../geolocaACB/DOCKER.md#preparar-y-desplegar).
2. Prepara los archivos de entorno y secretos requeridos por cada guía y
   despliega ambos clústeres desde un manager:

   ```powershell
   .\swarm\mysql\deploy-mysql.ps1
   .\swarm\postgres\deploy.ps1
   ```

3. Antes de iniciar las aplicaciones, copia `adminACB/.env.example` a `.env`
   fuera del control de versiones y completa `ACB_MYSQL_ROOT_PASSWORD`,
   `ACB_POSTGRES_APP_PASSWORD` y `ACB_TLS_TRUSTSTORE_PASSWORD_URL`. Los valores
   de las dos contraseñas de aplicación deben coincidir con los secretos
   usados por los stacks. Protege el acceso al host Docker; las variables de
   entorno de los contenedores Compose pueden inspeccionarse.
4. Detén el Compose local para evitar conexiones a las bases standalone e
   inicia solo las aplicaciones contra las redes de HA:

   ```powershell
   docker compose -f docker-compose.ha.yml up --build -d
   ```

   `docker-compose.ha.yml` no inicia ni migra bases de datos. Requiere Docker
   Compose v2.24 o posterior para limpiar los `depends_on` heredados.

La aplicación de Operaciones conserva el endpoint `acb_postgres_db:5432`.
Routes, Users y Auth conservan `acb_mysql_db:3306` para escrituras y usan el
`SPRING_DATASOURCE_READ_URL` de MySQL Router en el puerto `3307` para
transacciones de solo lectura. El overlay de aplicaciones se une a las redes
externas `acb-postgres-net` y `acb-mysql-net`; `acb-net` es una red bridge local
y no se usa como red de Swarm.

## Datos existentes y recuperación

Desplegar estos stacks crea volúmenes nuevos: no reutiliza ni copia los
volúmenes locales `acb_mysql_data` y `acb_postgres_data`. Antes del corte,
detén escrituras, crea y verifica respaldos lógicos, restaura en los nuevos
clústeres y valida la aplicación. Mantén intactos los volúmenes anteriores
hasta verificar la restauración y el corte; no se ejecuta una migración
automática.

Consulta las guías por motor para recuperación de miembros, pérdida de quorum,
TLS y rotación de secretos. No fuerces reconfiguración ni promociones manuales
para ocultar la pérdida de quorum. El entorno de trabajo no tiene un Swarm
activo de tres nodos, por lo que la validación realizada es de configuración
estática; el failover real debe probarse en un entorno de integración antes de
producción.
