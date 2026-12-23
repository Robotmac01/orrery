# frozen_string_literal: true

module Orrery
  # Fetches from the wider web for Horizon, stellar.toml and sign in. Any object
  # with the same request method can take its place.
  class HTTP
    Answer = ::Struct.new(:status, :body) do
      def ok? = status.between?(200, 299)

      def json
        value = JSON.parse(body)
        value.is_a?(Hash) ? value : raise(NetworkError, "The server sent something that is not an answer")
      rescue JSON::ParserError
        raise NetworkError, "The server sent something that is not JSON"
      end
    end

    # @param limit [Integer] the largest answer to accept, in bytes
    def initialize(timeout: 20, limit: 16 * 1024 * 1024, headers: {})
      @timeout = timeout
      @limit = limit
      @headers = headers
    end

    # Redirects are not followed, so an answer always comes from the address asked.
    def request(verb, url, body: nil, headers: {}, limit: @limit)
      require "net/http"
      require "openssl"
      uri = URI(url)
      kind = { get: Net::HTTP::Get, post: Net::HTTP::Post }.fetch(verb)
      message = kind.new(uri, { "Accept" => "application/json", "User-Agent" => "orrery-ruby/#{VERSION}" }.merge(@headers, headers))
      message.body = body if body
      options = { use_ssl: uri.scheme == "https", open_timeout: @timeout, read_timeout: @timeout }
      Net::HTTP.start(uri.host, uri.port, **options) do |http|
        http.request(message) do |response|
          text = +""
          response.read_body do |chunk|
            text << chunk
            raise NetworkError, "#{uri.host} sent more than #{limit / 1024} KB" if text.bytesize > limit
          end
          return Answer.new(response.code.to_i, text.force_encoding(Encoding::UTF_8))
        end
      end
    rescue SystemCallError, SocketError, IOError, Timeout::Error, OpenSSL::SSL::SSLError, Net::ProtocolError => e
      raise NetworkError, "#{uri.host} could not be reached (#{e.class})"
    end
  end
end
