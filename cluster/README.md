# Cluster ACB - Prototipo 4

ACB corriendo en **dos máquinas** con Kubernetes (k3s): **nodo A** y **nodo B**.

| Máquina | Qué corre |
|---|---|
| Nodo A (servidor k3s) | Control de Kubernetes; Gateway, Operation y GPS (1 copia + 1 HAProxy de cada uno); bases principales + réplica 1 (MySQL, Postgres); Mongo; Redis GPS; Auth, Users, Routes, Paths; proxys nginx; web admin y app de guías |
| Nodo B (agente k3s) | Gateway, Operation y GPS (1 copia + 1 HAProxy de cada uno); réplicas tibias (réplica 2) de MySQL y Postgres |

Si se apaga B, el sistema sigue funcionando desde A. Si se apaga A, se cae todo, porque A tiene las bases principales y el control de Kubernetes. Para evitarlo se necesitarían 3 máquinas.

## Patrones

| Patrón | Dónde |
|---|---|
| Cluster | k3s con 2 nodos; Gateway, Operation y GPS con 2 copias, nunca las dos en la misma máquina (`k8s/*.yaml`) |
| Load Balancer | HAProxy del equipo, 2 por componente (uno por máquina): `k8s/*-lb.cfg` |
| Service Discovery | Services *headless* (`gateway-backends`, `operations-backends`, `gps-backends`): el DNS de Kubernetes le da a HAProxy la lista de copias listas |
| Replication (Warm Spare) | Réplica 2 de MySQL y Postgres en el nodo B (`compose/adminACB.nodo-*.yml`). Convertirla en principal es manual |
| Retry (táctica) | `retries 3` + `option redispatch` + `timeout connect 1s` en los HAProxy: si una copia no responde, se reintenta en otra |
| Secure Channel (P3) | Todo lo que viaja entre A y B va con TLS. Redis GPS tiene un puerto TLS para las copias de GPS del cluster (`compose/redis-tls`, `certificado-redis-gps.sh`) |
| Reverse Proxy (P3) | Los nginx siguen siendo la única entrada. El Gateway no queda expuesto a la red (puente `compose/gateway-puente.cfg`) |
| Network Segmentation (P3) | `segmentacion-red.sh`: cada máquina solo acepta en sus puertos internos a la otra máquina del cluster |

## Archivos

| Archivo | Para qué |
|---|---|
| `k8s/00-base.yaml` | Espacio de nombres `acb` |
| `k8s/operation.yaml`, `k8s/gateway.yaml`, `k8s/gps.yaml` | Copias, HAProxy y Services de cada componente |
| `k8s/*-lb.cfg` | Configuración de HAProxy del equipo, adaptada para preguntarle la lista de copias a Kubernetes |
| `compose/<repo>.nodo-a.yml`, `compose/adminACB.nodo-b.yml` | Ajustes de docker-compose de cada máquina (se copian a cada repo como `docker-compose.nodo-a.yml` / `docker-compose.nodo-b.yml`) |
| `compose/gateway-puente.cfg` | HAProxy de docker-compose que pasa las peticiones de los nginx, el BFF y GPS al Gateway de Kubernetes |
| `compose/redis-tls/redis-server` | Agrega el puerto TLS a Redis GPS sin cambiar el script de arranque del equipo |
| `desplegar-k8s.sh` | Crea todo en Kubernetes (se corre en A) |
| `segmentacion-red.sh` | Reglas de red de cada máquina (se corre en A y en B) |
| `certificado-redis-gps.sh` | Crea el certificado de Redis GPS con la CA del proyecto |

## Montaje en otras máquinas

En estos pasos, `IP_A` y `IP_B` son las IP de cada máquina en la red, y `IFACE_A` y `IFACE_B` el nombre de su interfaz de red (`ip -4 addr`).

### 0. Requisitos

1. Dos máquinas con Ubuntu (o máquinas virtuales). Si son máquinas virtuales en Windows con VirtualBox:
   1. Apagar Hyper-V: `bcdedit /set hypervisorlaunchtype off` como administrador, desactivar "Integridad de memoria" y reiniciar.
   2. Usar un adaptador de red en modo **puente** (bridged), para que la máquina virtual tenga IP propia en la red. Si las descargas van muy lentas, agregar un segundo adaptador **NAT** y darle prioridad para internet con `route-metric` en netplan.
2. Las dos máquinas en la **misma red**. Muchas redes Wi-Fi de universidad no dejan que los equipos se hablen entre sí. Lo más seguro es el hotspot de un celular.
3. Docker en las dos: `curl -fsSL https://get.docker.com | sudo sh` y `sudo usermod -aG docker $USER` (cerrar sesión y volver a entrar).
4. Los 5 repos clonados como carpetas hermanas, junto con `Start-ACB.sh` y `Seed-Demo.sh` del repo de integración, en el nodo A. En el nodo B basta `adminACB`.

### 1. Kubernetes (k3s)

En A:

```
sudo mkdir -p /etc/rancher/k3s && printf 'service-node-port-range: "5000-32767"\nkube-controller-manager-arg:\n  - "node-monitor-grace-period=20s"\n' | sudo tee /etc/rancher/k3s/config.yaml
curl -sfL https://get.k3s.io | sh -s - server --node-ip IP_A --advertise-address IP_A --flannel-iface IFACE_A --write-kubeconfig-mode 644 --disable traefik --disable servicelb
sudo cat /var/lib/rancher/k3s/server/node-token
```

En B, con el token que mostró A:

```
curl -sfL https://get.k3s.io | K3S_URL=https://IP_A:6443 K3S_TOKEN=EL_TOKEN sh -s - agent --node-ip IP_B --flannel-iface IFACE_B
```

En A, `kubectl get nodes` debe mostrar las dos máquinas en `Ready`.

### 2. Ajustes para Linux en el nodo A

1. `Start-ACB.sh` se detiene sin mensaje en Linux por `((attempt++))` con `set -e`:
   ```
   sed -i 's/((attempt++))/attempt=$((attempt+1))/' Start-ACB.sh
   ```
2. Que `Start-ACB.sh` use los archivos `docker-compose.nodo-a.yml` de cada repo:
   ```
   sed -i 's|docker compose -f "$compose"|docker compose -f "$compose" $([[ -f docker-compose.nodo-a.yml ]] \&\& echo -f docker-compose.nodo-a.yml)|' Start-ACB.sh
   ```
3. Con kernel 6.19 a 7.0.13, `mongo:8.0` no arranca (bug SERVER-121912). En ese caso, en `geolocaACB/docker-compose.yml`, cambiar `mongo:8.0` por `mongo:7.0`.
4. Correr `bash Start-ACB.sh --prepare-only` y darles permisos de lectura a los certificados (se generan con 600):
   ```
   cd ~/.local/share/ACB/tls-dev && chmod 644 *.crt *.key *.pem *.p12 && chmod 600 ca.key
   ```
5. Crear el certificado de Redis GPS:
   ```
   bash adminACB/cluster/certificado-redis-gps.sh
   ```

### 3. docker-compose de cada máquina

En A, desde la carpeta que contiene los repos:

```
cp adminACB/cluster/compose/adminACB.nodo-a.yml adminACB/docker-compose.nodo-a.yml
cp adminACB/cluster/compose/gatewayACB.nodo-a.yml gatewayACB/docker-compose.nodo-a.yml
cp adminACB/cluster/compose/geolocaACB.nodo-a.yml geolocaACB/docker-compose.nodo-a.yml
grep -q '^ACB_NODO_B_IP=' adminACB/.env || echo "ACB_NODO_B_IP=IP_B" >> adminACB/.env
```

En B, copiar desde A los certificados y el `.env` de adminACB, y arrancar las réplicas tibias:

```
mkdir -p ~/.local/share/ACB && scp -r USUARIO_A@IP_A:.local/share/ACB/tls-dev ~/.local/share/ACB/ && rm -f ~/.local/share/ACB/tls-dev/ca.key
scp USUARIO_A@IP_A:RUTA_A/adminACB/.env adminACB/.env && echo "ACB_NODO_A_IP=IP_A" >> adminACB/.env
cp adminACB/cluster/compose/adminACB.nodo-b.yml adminACB/docker-compose.nodo-b.yml
cd adminACB && docker compose -f docker-compose.yml -f docker-compose.nodo-b.yml up -d acb_mysql_replica_2 acb_postgres_replica_2
```

Si la ruta de los certificados en B no es la misma que en A, corregir `ACB_TLS_DIR` en el `.env` de B.

### 4. Segmentación de red

En A: `sudo bash adminACB/cluster/segmentacion-red.sh --rol a --ip-propia IP_A --ip-par IP_B`

En B: `sudo bash adminACB/cluster/segmentacion-red.sh --rol b --ip-propia IP_B --ip-par IP_A`

Las reglas se borran al reiniciar la máquina: hay que volver a correrlo.

### 5. Arrancar

En A, con B ya prendida y con sus réplicas arriba:

```
bash Start-ACB.sh
bash adminACB/cluster/desplegar-k8s.sh --nodo-a-ip IP_A
```

`Start-ACB.sh` debe terminar en "ACB listo", y `desplegar-k8s.sh` debe mostrar 12 pods en `Running`, 6 por máquina.

**No correr `Start-ACB.sh` con B apagada:** el script que configura las réplicas de MySQL espera a la réplica tibia de B.

Las imágenes salen de Docker Hub (`arquisuaveacb/acb-api-gateway:p4`, `arquisuaveacb/acb-admin-operation:p4`, `arquisuaveacb/acb-gps:p4`). Si cambia el código, hay que construirlas y subirlas de nuevo, descargarlas en las dos máquinas (`sudo k3s crictl pull IMAGEN`) y luego correr `desplegar-k8s.sh --reiniciar`.

## Pruebas

En A:

```
kubectl -n acb get pods -o wide
echo | openssl s_client -connect 127.0.0.1:6390 -servername acb-gps-redis -CAfile ~/.local/share/ACB/tls-dev/ca.crt 2>/dev/null | grep 'Verify return code'
```

Desde otro equipo de la red (por ejemplo, PowerShell): `Test-NetConnection IP_A -Port 8443` debe dar True y `Test-NetConnection IP_A -Port 6390` debe dar False.

Prueba de falla, en A:

```
while true; do printf '%s ' "$(date +%T)"; curl -sk -o /dev/null -m 5 -w '%{http_code}  %{time_total}s\n' https://localhost:8443/api/geo/routes; sleep 1; done
```

y en otra pestaña `kubectl get nodes -w`. En B: `nmcli radio wifi off`, esperar un minuto, `nmcli radio wifi on`. Resultado esperado: todas las peticiones en 200; durante unos 45 segundos algunas tardan 1 a 3 segundos (reintentos), hasta que Kubernetes marca B como `NotReady`. Cuando B vuelve, se reintegra sola.

## Volver atrás

En A: `kubectl delete namespace acb`, borrar los `docker-compose.nodo-a.yml` de cada repo, `sudo bash adminACB/cluster/segmentacion-red.sh --quitar` y correr `Start-ACB.sh`. El sistema vuelve a quedar como antes, todo en una máquina. Antes de eso, apagar las réplicas de B. La réplica 2 de MySQL vuelve a A y se pone al día sola. La de Postgres hay que recrearla: borrar el slot en la principal (`docker exec acb_postgres_db su-exec postgres psql -d acb_operation_db -c "SELECT pg_drop_replication_slot('acb_replica_2');"`) y el volumen `adminacb_acb_postgres_replica_2_data` de A.
