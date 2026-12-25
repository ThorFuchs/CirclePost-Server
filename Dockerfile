# circle-provider in a container. Developer preview: no conformance,
# qualification or security claim. docs/guides/container.md says how to run it.
FROM swift:6.4-noble AS build
WORKDIR /src
COPY server/Package.swift server/Package.resolved server/
RUN swift package --package-path server resolve --force-resolved-versions
COPY server server
RUN swift build --package-path server --product circle-provider -c release \
      --static-swift-stdlib -Xlinker -s --force-resolved-versions \
 && install -D "$(swift build --package-path server -c release --show-bin-path)/circle-provider" /out/circle-provider

FROM ubuntu:24.04
LABEL org.opencontainers.image.source="https://github.com/ThorFuchs/CirclePost-Server" \
      org.opencontainers.image.description="CirclePost Delivery Service in Swift, developer preview" \
      org.opencontainers.image.licenses="Apache-2.0"
COPY --from=build /out/circle-provider /usr/local/bin/circle-provider
COPY vendor/circlepost-spec/capabilities-core.json LICENSE /usr/share/circle-provider/
RUN install -d -o 10001 -g 10001 -m 700 /data
USER 10001:10001
VOLUME /data
EXPOSE 8080
# The first value of an option counts, so these stay as they are. A run adds
# --origin, and --admission for an address that others can reach.
ENTRYPOINT ["circle-provider", "--capabilities", "/usr/share/circle-provider/capabilities-core.json", \
            "--host", "0.0.0.0", "--port", "8080", "--dir", "/data"]
