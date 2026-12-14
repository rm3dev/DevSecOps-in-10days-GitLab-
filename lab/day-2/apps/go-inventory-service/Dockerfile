FROM mirror.gcr.io/library/golang:1.24-alpine AS build
WORKDIR /build
COPY go.mod main.go ./
RUN go build -o /inventory-service .

FROM scratch
COPY --from=build /inventory-service /inventory-service
EXPOSE 8080
ENTRYPOINT ["/inventory-service"]
