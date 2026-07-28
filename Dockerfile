FROM thevlang/vlang:alpine AS build

WORKDIR /src
COPY v.mod ./
COPY src ./src
RUN mkdir build \
    && v -prod -o build/vacuum-pinning-lab src/main.v

FROM alpine:3.22

WORKDIR /app
COPY --from=build /src/build/vacuum-pinning-lab /app/bin/vacuum-pinning-lab
COPY public /app/public

ENV PORT=8080
EXPOSE 8080
USER nobody:nobody

HEALTHCHECK --interval=5s --timeout=3s --start-period=2s --retries=5 \
  CMD ["/app/bin/vacuum-pinning-lab", "--healthcheck"]

ENTRYPOINT ["/app/bin/vacuum-pinning-lab"]
