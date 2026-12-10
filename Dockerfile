FROM dart:stable AS build

WORKDIR /app

COPY tenavix_server/pubspec.* ./tenavix_server/
WORKDIR /app/tenavix_server

RUN dart pub get

COPY tenavix_server/ ./

RUN dart analyze
RUN dart compile exe bin/server.dart -o bin/server

FROM debian:bookworm-slim

RUN apt-get update && apt-get install -y --no-install-recommends \
    ca-certificates \
    && rm -rf /var/lib/apt/lists/*

WORKDIR /app

COPY --from=build /app/tenavix_server/bin/server /app/server

ENV PORT=8080

EXPOSE 8080

CMD ["/app/server"]
