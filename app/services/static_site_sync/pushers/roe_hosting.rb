# frozen_string_literal: true

require "net/http"
require "uri"
require "json"

module StaticSiteSync
  module Pushers
    # Pusher for Roe Hosting (Cloudflare Workers + R2).
    #
    # Uses `config.host` as the site's base URL (e.g. https://the-briefcase.go-roe.net)
    # and `config.password` (encrypted at rest) as the per-site Bearer token.
    # Reuses a single keep-alive HTTPS connection per push so uploading dozens
    # of static files finishes in a couple of seconds.
    class RoeHosting < Base
      OPEN_TIMEOUT = 15
      READ_TIMEOUT = 120

      MIME_TYPES = {
        ".html" => "text/html; charset=utf-8",
        ".htm"  => "text/html; charset=utf-8",
        ".css"  => "text/css; charset=utf-8",
        ".js"   => "application/javascript; charset=utf-8",
        ".mjs"  => "application/javascript; charset=utf-8",
        ".json" => "application/json; charset=utf-8",
        ".xml"  => "application/xml; charset=utf-8",
        ".rss"  => "application/rss+xml; charset=utf-8",
        ".atom" => "application/atom+xml; charset=utf-8",
        ".txt"  => "text/plain; charset=utf-8",
        ".svg"  => "image/svg+xml",
        ".png"  => "image/png",
        ".jpg"  => "image/jpeg",
        ".jpeg" => "image/jpeg",
        ".gif"  => "image/gif",
        ".webp" => "image/webp",
        ".avif" => "image/avif",
        ".ico"  => "image/x-icon",
        ".woff" => "font/woff",
        ".woff2" => "font/woff2",
        ".ttf"  => "font/ttf",
        ".otf"  => "font/otf",
        ".mp3"  => "audio/mpeg",
        ".m4a"  => "audio/mp4",
        ".ogg"  => "audio/ogg",
        ".wav"  => "audio/wav",
        ".mp4"  => "video/mp4",
        ".webm" => "video/webm",
        ".pdf"  => "application/pdf",
        ".zip"  => "application/zip"
      }.freeze

      def test_connection
        uri = endpoint_uri("/_roe/ping")
        with_http(uri) do |http|
          req = Net::HTTP::Get.new(uri.request_uri)
          req["Authorization"] = "Bearer #{@config.password}"
          res = http.request(req)
          handle_response!(res, context: "Connection test")
        end
        true
      rescue SocketError
        raise Pusher::ConnectionError, unresolved_host_message
      rescue OpenSSL::SSL::SSLError => e
        raise Pusher::CertificateError, "TLS verification failed for #{@config.host}: #{e.message}"
      rescue Pusher::ConnectionError
        raise
      rescue StandardError => e
        raise Pusher::ConnectionError, "Could not connect to Roe Hosting: #{e.message}"
      end

      def push!(diff)
        base = endpoint_uri("/")
        with_http(base) do |http|
          walk(
            diff,
            upload: ->(rel) { upload_file(http, rel) },
            delete: ->(rel) { delete_file(http, rel) }
          )
        end
      rescue SocketError
        raise Pusher::ConnectionError, unresolved_host_message
      rescue OpenSSL::SSL::SSLError => e
        raise Pusher::CertificateError, "TLS verification failed for #{@config.host}: #{e.message}"
      rescue Pusher::ConnectionError, Pusher::TransferError
        raise
      rescue StandardError => e
        raise Pusher::TransferError, "Roe Hosting push failed: #{e.message}"
      end

      def ping_info
        uri = endpoint_uri("/_roe/ping")
        with_http(uri) do |http|
          req = Net::HTTP::Get.new(uri.request_uri)
          req["Authorization"] = "Bearer #{@config.password}"
          res = http.request(req)
          handle_response!(res, context: "Ping")
          JSON.parse(res.body.to_s)
        end
      end

      def list_domains
        uri = endpoint_uri("/_roe/domains")
        with_http(uri) do |http|
          req = Net::HTTP::Get.new(uri.request_uri)
          req["Authorization"] = "Bearer #{@config.password}"
          res = http.request(req)
          handle_response!(res, context: "List custom domains")
          JSON.parse(res.body.to_s)
        end
      end

      def add_domain(hostname)
        uri = endpoint_uri("/_roe/domains")
        with_http(uri) do |http|
          req = Net::HTTP::Post.new(uri.request_uri)
          req["Authorization"] = "Bearer #{@config.password}"
          req["Content-Type"]  = "application/json"
          req.body = JSON.generate({ hostname: hostname.to_s.strip })
          res = http.request(req)
          handle_response!(res, context: "Add custom domain")
          JSON.parse(res.body.to_s)
        end
      end

      def remove_domain(hostname)
        uri = endpoint_uri("/_roe/domains/#{URI.encode_uri_component(hostname.to_s.strip)}")
        with_http(uri) do |http|
          req = Net::HTTP::Delete.new(uri.request_uri)
          req["Authorization"] = "Bearer #{@config.password}"
          res = http.request(req)
          handle_response!(res, context: "Remove custom domain")
          JSON.parse(res.body.to_s)
        end
      end

      private

      def upload_file(http, rel)
        full_path = @root.join(rel)
        uri = endpoint_uri("/_roe/files/#{encode_rel_path(rel)}")
        req = Net::HTTP::Put.new(uri.request_uri)
        req["Authorization"] = "Bearer #{@config.password}"
        req["Content-Type"]  = content_type_for(rel)
        req.body = File.binread(full_path)

        res = http.request(req)
        handle_response!(res, context: "Upload #{rel}", error_class: Pusher::TransferError)
      end

      def delete_file(http, rel)
        uri = endpoint_uri("/_roe/files/#{encode_rel_path(rel)}")
        req = Net::HTTP::Delete.new(uri.request_uri)
        req["Authorization"] = "Bearer #{@config.password}"

        res = http.request(req)
        handle_response!(res, context: "Delete #{rel}", error_class: Pusher::TransferError)
      end

      def endpoint_uri(path)
        raw = @config.host.to_s.strip
        raw = "https://#{raw}" unless raw.match?(%r{\Ahttps?://}i)
        base = URI.parse(raw.chomp("/"))
        URI.parse("#{base.scheme}://#{base.host}#{":#{base.port}" unless [ 80, 443 ].include?(base.port)}#{path}")
      rescue URI::InvalidURIError => e
        raise Pusher::ConnectionError, "Invalid Roe Hosting URL (#{@config.host}): #{e.message}"
      end

      def encode_rel_path(rel)
        rel.to_s.split("/").map { |seg| URI.encode_uri_component(seg) }.join("/")
      end

      def content_type_for(rel)
        MIME_TYPES[File.extname(rel).downcase] || "application/octet-stream"
      end

      def with_http(uri)
        http = Net::HTTP.new(uri.host, uri.port)
        http.use_ssl = (uri.scheme == "https")
        http.verify_mode = @config.verify_tls? ? OpenSSL::SSL::VERIFY_PEER : OpenSSL::SSL::VERIFY_NONE if http.use_ssl?
        http.open_timeout = OPEN_TIMEOUT
        http.read_timeout = READ_TIMEOUT
        http.start { |conn| yield conn }
      end

      def handle_response!(res, context:, error_class: Pusher::ConnectionError)
        code = res.code.to_i
        return if code >= 200 && code < 300

        if code == 401 || code == 403
          raise error_class, "#{context}: invalid or unauthorized Roe Hosting token (HTTP #{code})."
        end

        detail = begin
          JSON.parse(res.body.to_s)["error"]
        rescue StandardError
          res.body.to_s.strip.first(160)
        end
        raise error_class, "#{context} failed (HTTP #{code}): #{detail.presence || res.message}"
      end
    end
  end
end
