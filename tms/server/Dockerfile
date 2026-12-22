FROM golang:1.27-alpine AS build
WORKDIR /src
COPY go.mod go.sum ./
RUN go mod download
COPY . .
RUN CGO_ENABLED=0 go build -trimpath -ldflags="-s -w" -o /out/tms ./cmd/tms

FROM alpine:3.22
RUN apk add --no-cache ca-certificates tzdata && adduser -D -H -u 10001 tms
COPY --from=build /out/tms /usr/local/bin/tms
USER tms
WORKDIR /data
ENV TMS_ADDR=:8080
EXPOSE 8080
ENTRYPOINT ["tms"]
CMD ["serve"]
