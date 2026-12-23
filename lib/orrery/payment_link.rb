# frozen_string_literal: true

require "uri"

module Orrery
  # A request to be paid, as a link or QR code that Stellar wallets open (SEP-7).
  #
  #   link = Orrery::PaymentLink.new(to: "G...", amount: "10.5", memo: "Invoice 42")
  #   link.to_s                       # => "web+stellar:pay?destination=G..."
  #   File.binwrite("pay.png", link.png)
  class PaymentLink
    START = "web+stellar:pay?"
    MESSAGE_LIMIT = 300
    # Fixed by SEP-7, so this signature can never be mistaken for a transaction's.
    SIGNED_PREFIX = ("\0".b * 35) + "\x04".b + "stellar.sep.7 - URI Scheme".b
    MEMOS = { memo_text: "MEMO_TEXT", memo_id: "MEMO_ID", memo_hash: "MEMO_HASH", memo_return: "MEMO_RETURN" }.freeze
    NETWORKS = [Network::MAINNET, Network::TESTNET].freeze

    # The link is not signed, or not by the website it names.
    class Unproven < Error; end

    attr_reader :to, :amount, :asset, :memo, :message, :callback, :network, :domain, :signature

    # @param amount [String, nil] nil lets the payer choose, as for a donation
    # @param memo [String, Integer, XDR::Memo, nil] text up to 28 bytes, or a number
    # @param message [String, nil] shown to the payer and not stored on the network
    # @param callback [String, nil] an https address that should get the signed transaction instead of the network
    def initialize(to:, amount: nil, asset: "XLM", memo: nil, message: nil, callback: nil, network: Network::MAINNET)
      @to = Address.parse(to)
      raise InvalidInput, "A payment link needs a G or M address" unless %i[account muxed_account].include?(@to.kind)

      @amount = amount && Amount.format(positive(amount))
      @asset = Asset.parse(asset)
      @memo = memo
      @message = message
      @callback = callback
      @network = network
      raise InvalidInput, "The message is at most #{MESSAGE_LIMIT} characters" if message && message.length > MESSAGE_LIMIT
      raise InvalidInput, "The callback must be an https address" if callback && !https?(callback)

      @text = write
    end

    class << self
      # Reads a link someone gave you. Check who made it with verify before you
      # trust its domain.
      def parse(text)
        text = text.to_s
        raise InvalidInput, "That is not a Stellar payment link" unless text.start_with?(START) && text.ascii_only?

        pairs = text.delete_prefix(START).split("&").map { |pair| pair.split("=", 2) }
        names = pairs.map(&:first)
        raise InvalidInput, "The link says the same thing twice" if names.uniq.length != names.length
        raise InvalidInput, "The signature must come last in the link" if names.include?("signature") && names.last != "signature"

        link = from_fields(pairs.to_h { |name, value| [name, unescape(value.to_s)] })
        link.send(:keep, text)
      end

      def escape(value) = value.to_s.b.gsub(/[^A-Za-z0-9\-._~]/n) { |byte| format("%%%02X", byte.ord) }.force_encoding(Encoding::UTF_8)

      private

      # Many programs write a space as a plus sign.
      def unescape(value)
        text = value.b.tr("+", " ").gsub(/%\h\h/n) { |code| code[1, 2].hex.chr }.force_encoding(Encoding::UTF_8)
        text.valid_encoding? ? text : raise(InvalidInput, "The link holds text that cannot be read")
      end

      def from_fields(fields)
        raise InvalidInput, "The link does not say who to pay" unless fields["destination"]

        passphrase = fields["network_passphrase"]
        network = passphrase ? NETWORKS.find { |known| known.passphrase == passphrase } || Network.new("custom", passphrase, []) : Network::MAINNET
        callback = fields["callback"]
        raise InvalidInput, "The callback must start with url:" if callback && !callback.start_with?("url:")

        link = new(to: fields["destination"], amount: fields["amount"], asset: asset(fields), memo: memo(fields),
                   message: fields["msg"], callback: callback&.delete_prefix("url:"), network: network)
        link.send(:claim, fields["origin_domain"], fields["signature"]&.tr(" ", "+"))
      end

      def asset(fields)
        code, issuer = fields.values_at("asset_code", "asset_issuer")
        return "#{code}:#{issuer}" if code && issuer
        raise InvalidInput, "The link names an asset without its issuer" if (code && code != "XLM") || issuer

        "XLM"
      end

      def memo(fields)
        value, type = fields.values_at("memo", "memo_type")
        return unless value

        case type
        when nil, "MEMO_TEXT" then value
        when "MEMO_ID" then value.match?(/\A\d{1,20}\z/) ? Integer(value, 10) : raise(InvalidInput, "The link's memo is not a number")
        when "MEMO_HASH", "MEMO_RETURN" then XDR::Memo.new(MEMOS.key(type), hash_bytes(value))
        else raise InvalidInput, "#{type} is not a kind of memo"
        end
      end

      def hash_bytes(value)
        bytes = value.tr(" ", "+").unpack1("m0")
        bytes.bytesize == 32 ? bytes : raise(InvalidInput, "The link's memo must be 32 bytes")
      rescue ArgumentError
        raise InvalidInput, "The link's memo is not written correctly"
      end
    end

    # Proves the link came from your website. Publish the key's address as
    # URI_REQUEST_SIGNING_KEY in the stellar.toml of that domain.
    #
    # @return [PaymentLink] a signed copy
    def sign(key, domain:)
      domain = StellarToml.check(domain)
      unsigned = "#{write}&origin_domain=#{domain}"
      signature = [key.sign(SIGNED_PREFIX + unsigned.b)].pack("m0")
      dup.send(:claim, domain, signature).send(:keep, "#{unsigned}&signature=#{self.class.escape(signature)}")
    end

    def signed? = !signature.nil?

    # Asks the website named in the link for its key and checks the signature.
    #
    # @return [String] the domain that made it
    # @raise [Unproven] when it is not signed, or was changed
    def verify(http: HTTP.new)
      raise Unproven, "This link does not say which website made it" unless domain && signature

      key = StellarToml.fetch(domain, http: http)["URI_REQUEST_SIGNING_KEY"]
      raise Unproven, "#{domain} does not publish a key for payment links" unless key.is_a?(String)
      raise Unproven, "This link was not signed by #{domain}, or was changed" unless signed_by?(key)

      domain
    end

    def signed_by?(key)
      return false unless signature

      key = KeyPair.from_address(key) unless key.is_a?(KeyPair)
      key.verify(signature.unpack1("m0"), SIGNED_PREFIX + to_s.b.sub(/&signature=[^&]*\z/n, ""))
    rescue ArgumentError
      false
    end

    def to_s = @text

    # A QR code as an SVG image, sharp at any size. Safe to place in a web page.
    def svg = qr.as_svg(module_size: 4, offset: 16, fill: "ffffff", use_path: true, viewbox: true)

    # A QR code as the bytes of a PNG image.
    # @param size [Integer] width and height in pixels
    def png(size: 600) = qr.as_png(size: size, border_modules: 4).to_s

    def ==(other) = other.is_a?(PaymentLink) && to_s == other.to_s
    alias eql? ==
    def hash = to_s.hash
    def inspect = "#<Orrery::PaymentLink #{amount || "any amount of"} #{asset.code} to #{to}>"

    private

    def qr
      require "rqrcode"
      begin
        RQRCode::QRCode.new(to_s, level: :m)
      rescue RQRCodeCore::QRCodeRunTimeError
        raise InvalidInput, "This link is too long for a QR code. Shorten the message or callback."
      end
    end

    def positive(amount)
      units = Amount.stroops(amount)
      units.positive? ? units : raise(InvalidInput, "The amount must be above zero")
    end

    def https?(address)
      uri = URI.parse(address)
      uri.is_a?(URI::HTTPS) && !uri.host.to_s.empty?
    rescue URI::InvalidURIError
      false
    end

    def write
      fields = { destination: to, amount: amount }
      fields.update(asset_code: asset.code, asset_issuer: asset.issuer) unless asset.native?
      fields.update(memo_fields)
      fields[:callback] = "url:#{callback}" if callback
      fields[:msg] = message
      fields[:network_passphrase] = network.passphrase unless network.passphrase == Network::MAINNET.passphrase
      START + fields.compact.map { |name, value| "#{name}=#{self.class.escape(value)}" }.join("&")
    end

    def memo_fields
      memo = Transaction.memo(@memo)
      return {} if memo.switch == :memo_none

      value = %i[memo_hash memo_return].include?(memo.switch) ? [memo.value].pack("m0") : memo.value
      { memo: value, memo_type: MEMOS.fetch(memo.switch) }
    end

    def claim(domain, signature)
      @domain = domain
      @signature = signature
      self
    end

    # Signatures cover the exact text, so a link that was read is never rewritten.
    def keep(text)
      @text = text
      self
    end
  end
end
