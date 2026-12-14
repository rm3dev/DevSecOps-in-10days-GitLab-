FROM mirror.gcr.io/library/maven:3.9-eclipse-temurin-17 AS build
WORKDIR /build
COPY pom.xml .
RUN mvn -B -q dependency:go-offline
COPY src ./src
RUN mvn -B -q package -DskipTests

FROM mirror.gcr.io/library/eclipse-temurin:17-jre
RUN useradd -r -u 10001 appuser
COPY --from=build /build/target/payment-service-*.jar /srv/app.jar
USER appuser
EXPOSE 8080
ENTRYPOINT ["java", "-jar", "/srv/app.jar"]
