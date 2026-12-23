# DrimFlow 데모 앱 이미지. jar는 비공개라 저장소에 없다. k8s1에서 만들어 그 자리에만 두고 밖의 저장소에 올리지 않는다.
FROM docker.io/library/eclipse-temurin:21-jre
RUN useradd --system --uid 10001 --shell /usr/sbin/nologin drimflow
COPY app.jar /app/app.jar
USER 10001
EXPOSE 8080
ENTRYPOINT ["java", "-XX:MaxRAMPercentage=70", "-jar", "/app/app.jar"]
