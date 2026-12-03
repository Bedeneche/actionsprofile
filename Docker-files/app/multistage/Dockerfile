FROM maven:3.9.9-eclipse-temurin-21-jammy AS build

WORKDIR /workspace

# Copy the Maven descriptor first so dependency downloads can use Docker's cache.
COPY pom.xml ./
RUN mvn -B dependency:go-offline

# Build the source supplied in the Docker build context.
COPY src ./src
RUN mvn -B -DskipTests package

FROM tomcat:11.0.29-jdk21-temurin

RUN rm -rf /usr/local/tomcat/webapps/*
COPY --from=build /workspace/target/vprofile-v2.war /usr/local/tomcat/webapps/ROOT.war

EXPOSE 8080
CMD ["catalina.sh", "run"]
