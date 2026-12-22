FROM golang:1.27-alpine AS build
WORKDIR /src
COPY go.mod go.sum ./
RUN go mod download
COPY . .
RUN CGO_ENABLED=0 go build -trimpath -ldflags="-s -w" -o /out/notifigrammer ./cmd/notifigrammer

FROM alpine:3.22
RUN apk add --no-cache ca-certificates && adduser -D -H -u 10001 notifi && install -d -o notifi -m 700 /keys
COPY --from=build /out/notifigrammer /usr/local/bin/notifigrammer
USER notifi
EXPOSE 8090
ENTRYPOINT ["notifigrammer"]
CMD ["serve"]
