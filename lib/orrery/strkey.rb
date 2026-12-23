# frozen_string_literal: true

module Orrery
  # The text form of addresses and keys: a letter for the kind, the data, and a
  # checksum that catches typing mistakes. Defined by SEP-23.
  module StrKey
    ALPHABET = "ABCDEFGHIJKLMNOPQRSTUVWXYZ234567"

    KINDS = {
      account: 6 << 3,             # G
      secret: 18 << 3,             # S
      muxed_account: 12 << 3,      # M
      pre_auth_tx: 19 << 3,        # T
      hash_x: 23 << 3,             # X
      signed_payload: 15 << 3,     # P
      contract: 2 << 3,            # C
      liquidity_pool: 11 << 3,     # L
      claimable_balance: 1 << 3    # B
    }.freeze

    LENGTHS = {
      muxed_account: 40..40, claimable_balance: 33..33, signed_payload: 40..100
    }.tap { |lengths| lengths.default = 32..32 }.freeze

    class << self
      def encode(kind, payload)
        version = KINDS.fetch(kind) { raise InvalidInput, "Unknown kind #{kind.inspect}" }
        raise InvalidInput, "Wrong length for #{kind}" unless LENGTHS[kind].cover?(payload.bytesize)

        body = [version].pack("C") + payload.b
        base32(body + [checksum(body)].pack("S<"))
      end

      # @return [Array(Symbol, String)] the kind and its bytes
      def decode(text)
        raise InvalidInput, "Expected an address, got #{text.inspect}" unless text.is_a?(String)

        bytes = unbase32(text)
        raise InvalidInput, "#{shorten(text)} is too short to be an address" if bytes.bytesize < 35

        body = bytes.byteslice(0, bytes.bytesize - 2)
        kind = KINDS.key(body.getbyte(0))
        raise InvalidInput, "#{shorten(text)} does not start with a known letter" unless kind
        if [checksum(body)].pack("S<") != bytes.byteslice(-2, 2)
          raise InvalidInput, "#{shorten(text)} has a typing mistake: its checksum does not match"
        end

        payload = body.byteslice(1..)
        raise InvalidInput, "#{shorten(text)} is the wrong length" unless LENGTHS[kind].cover?(payload.bytesize)

        check_payload(kind, payload, text)
        [kind, payload]
      end

      def valid?(text, *kinds)
        kind, = decode(text)
        kinds.empty? || kinds.include?(kind)
      rescue InvalidInput
        false
      end

      private

      def check_payload(kind, payload, text)
        return unless kind == :signed_payload

        length = payload.byteslice(32, 4).unpack1("L>")
        padded = length + (-length % 4)
        fits = length.between?(1, 64) && payload.bytesize == 36 + padded
        raise InvalidInput, "#{shorten(text)} is not a valid signed payload" unless fits
        return if payload.byteslice(36 + length..).delete("\0").empty?

        raise InvalidInput, "#{shorten(text)} is not a valid signed payload"
      end

      # Secrets are never repeated in an error message.
      def shorten(text)
        text.start_with?("S") ? "That secret key" : text[0, 60].inspect
      end

      def base32(bytes)
        bits = bytes.unpack1("B*")
        bits.scan(/.{1,5}/).map { |chunk| ALPHABET[chunk.ljust(5, "0").to_i(2)] }.join
      end

      def unbase32(text)
        raise InvalidInput, "#{shorten(text)} is not an address" unless text.match?(/\A[A-Z2-7]{1,200}\z/)
        # These lengths can only come from a cut off or padded string.
        raise InvalidInput, "#{shorten(text)} is the wrong length" if [1, 3, 6].include?(text.length % 8)

        bits = text.each_char.map { |char| ALPHABET.index(char).to_s(2).rjust(5, "0") }.join
        spare = bits.length % 8
        raise InvalidInput, "#{shorten(text)} is not written correctly" if spare.positive? && bits[-spare..].include?("1")

        [bits[0, bits.length - spare]].pack("B*")
      end

      # CRC-16/XModem.
      def checksum(bytes)
        bytes.each_byte.reduce(0) do |crc, byte|
          crc ^= byte << 8
          8.times { crc = crc[15] == 1 ? ((crc << 1) ^ 0x1021) & 0xFFFF : (crc << 1) & 0xFFFF }
          crc
        end
      end
    end
  end
end
