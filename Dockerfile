# Etapa 1: Compilación y Construcción (Build Stage)
FROM maven:3.9.8-eclipse-temurin-21-alpine AS builder
WORKDIR /app

# Copiar el POM y descargar dependencias (aprovechamiento de caché de capas)
COPY pom.xml .
RUN mvn dependency:go-offline -B

# Copiar el código fuente y compilar el JAR omitiendo pruebas unitarias
COPY src ./src
RUN mvn clean package -DskipTests

# Extrae el jar de Spring Boot (app.jar + lib/) para la imagen final
RUN cp target/*.jar app.jar && java -Djarmode=tools -jar app.jar extract --destination extracted

# Etapa 2: Imagen de Ejecución Ligera (Runtime Stage)
FROM eclipse-temurin:21-jre-alpine

WORKDIR /app

# Usuario no-root por seguridad
RUN addgroup -S spring && adduser -S spring -G spring

# Jar extraído: primero las dependencias (capa que casi nunca cambia, se reutiliza
# entre builds) y luego el código propio. Arranca más rápido y con menos memoria
# que el fat-jar con jars anidados.
COPY --from=builder --chown=spring:spring /app/extracted/lib/ lib/
COPY --from=builder --chown=spring:spring /app/extracted/app.jar app.jar

USER spring:spring

EXPOSE 8086

ENV PORT=8086
ENV SERVER_PORT=8086

# preferIPv4Stack evita "Network unreachable" al salir por IPv6 (p. ej. hacia
# login.microsoftonline.com) en una red Docker sin IPv6 real.
ENV JAVA_OPTS="-Djava.net.preferIPv4Stack=true"

# JVM ligera para EC2 con poca RAM (docker-compose puede sobrescribirla con JVM_MEMORY_OPTS):
#  - MaxRAMPercentage=60: el heap se calcula sobre el mem_limit del contenedor y deja
#    el 40 % para metaspace, hilos y buffers nativos (evita OOMKilled).
#  - SerialGC: el GC con menor consumo de memoria propio; ideal con 1 CPU y heap pequeño.
#  - TieredStopAtLevel=1 + ReservedCodeCacheSize=48m: solo compilador C1; arranque más
#    rápido, menos CPU y ~40 MB menos de RSS. Para APIs CRUD la diferencia de rendimiento es mínima.
#  - Xss512k: pila de hilo a la mitad (1 MB por defecto).
#  - ExitOnOutOfMemoryError: si se queda sin heap muere y Docker lo reinicia (restart: unless-stopped)
#    en vez de quedar zombi respondiendo errores.
ENV JDK_JAVA_OPTIONS="-XX:MaxRAMPercentage=60 -XX:+UseSerialGC -XX:TieredStopAtLevel=1 -XX:ReservedCodeCacheSize=48m -Xss512k -XX:+ExitOnOutOfMemoryError"

# exec: java queda como PID 1 y recibe SIGTERM (apagado limpio con docker stop).
ENTRYPOINT ["sh", "-c", "exec java $JAVA_OPTS -jar app.jar"]
