# frozen_string_literal: true

require_relative "helper"

class WebAuthTest < Minitest::Test
  include Orrery
  SERVER = KeyPair.from_seed("\x05" * 32)
  VISITOR = KeyPair.from_seed("\x06" * 32)
  FRIEND = KeyPair.from_seed("\x07" * 32)
  WALLET = KeyPair.from_seed("\x08" * 32)
  SECRET = "0123456789abcdef0123456789abcdef"

  # Answers account lookups without a network.
  People = Struct.new(:accounts) do
    def account(address)
      found = accounts[address] || raise(Orrery::NotFound, "no account")
      raise found if found.is_a?(Exception)

      found
    end
  end

  # A website and its stellar.toml, reached through the same code as real ones.
  class Web
    include Orrery

    attr_reader :log

    def initialize(auth) = (@auth, @log = auth, [])

    def request(verb, url, body: nil, **)
      @log << [verb, url]
      uri = URI(url)
      return HTTP::Answer.new(200, toml(uri.host)) if uri.path == "/.well-known/stellar.toml"

      if verb == :get
        query = URI.decode_www_form(uri.query).to_h
        HTTP::Answer.new(200, JSON.generate(@auth.challenge(query["account"], memo: query["memo"], client_domain: query["client_domain"])))
      else
        HTTP::Answer.new(200, JSON.generate(token: @auth.token(JSON.parse(body)["transaction"])))
      end
    rescue Error => e
      HTTP::Answer.new(400, JSON.generate(error: e.message))
    end

    def toml(host)
      key = host == "wallet.example.com" ? WALLET : SERVER
      %(SIGNING_KEY = "#{key.address}"\nWEB_AUTH_ENDPOINT = "https://auth.example.com/sign-in"\n)
    end
  end

  def account(master: 1, medium: 0, signers: {})
    Client::Account.new("", 0, "0", "", { master: master, low: 0, medium: medium, high: 200 }, signers)
  end

  def server(accounts = {}, **options)
    options = { key: SERVER, home_domain: "example.com", web_auth_domain: "auth.example.com", token_secret: SECRET,
                client: People.new(accounts) }.merge(options)
    WebAuth::Server.new(**options)
  end

  def signed(server, *keys, account: VISITOR.address, **options)
    Transaction.from_base64(server.challenge(account, **options)["transaction"]).sign(*keys).to_base64
  end

  def rejected(text, &) = assert_includes(assert_raises(WebAuth::Rejected, &).message, text)

  # A challenge with one thing changed, signed by the real server key.
  def challenge(name: "example.com auth", value: ["\1" * 48].pack("m0"), source: VISITOR, sequence: -1, by: SERVER,
                from: SERVER, valid_after: Time.now.to_i, valid_until: Time.now.to_i + 300, memo: nil)
    builder = TransactionBuilder.new(source: from, sequence: sequence, valid_after: valid_after, valid_until: valid_until, memo: memo)
    builder.manage_data(name: name, value: value, source: source)
    yield builder if block_given?
    builder.build.sign(by)
  end

  def read(transaction, **options)
    WebAuth::Challenge.read(transaction.to_base64, server_account: SERVER, home_domain: "example.com",
                                                   web_auth_domain: "auth.example.com", account: VISITOR, **options)
  end

  def test_a_visitor_signs_in_from_a_domain_name_alone
    auth = server
    web = Web.new(auth)
    token = WebAuth.at("example.com", http: web).sign_in(VISITOR)
    assert_equal VISITOR.address, auth.verify(token).account
    assert_equal %i[get get post], web.log.map(&:first)
  end

  def test_people_who_share_an_account_are_told_apart
    auth = server
    visitor = WebAuth.at("example.com", http: Web.new(auth))
    who = auth.verify(visitor.sign_in(VISITOR, memo: 77))
    assert_equal [VISITOR.address, 77, "#{VISITOR.address}:77"], [who.account, who.memo, who.subject]
    muxed = Address.muxed(VISITOR, 5).to_s
    assert_equal muxed, auth.verify(visitor.sign_in(VISITOR, account: muxed)).subject
    assert_raises(InvalidInput) { auth.challenge(muxed, memo: 1) }
    assert_raises(InvalidInput) { auth.challenge(Build::CONTRACT) }
  end

  def test_a_wallet_can_prove_which_wallet_it_is
    auth = server(client_domains: ["wallet.example.com"], http: Web.new(nil))
    visitor = WebAuth.at("example.com", http: Web.new(auth))
    token = visitor.sign_in(VISITOR, client_domain: "wallet.example.com", client_key: WALLET)
    assert_equal "wallet.example.com", auth.verify(token).client_domain
    rejected("wallet.example.com did not sign") { visitor.sign_in(VISITOR, client_domain: "wallet.example.com") }
    rejected("is not a wallet") { visitor.sign_in(VISITOR, client_domain: "other.example.com") }
  end

  def test_a_challenge_works_once
    auth = server
    text = signed(auth, VISITOR)
    auth.token(text)
    rejected("already used") { auth.token(text) }
  end

  def test_only_the_account_can_sign
    auth = server
    rejected("did not sign") { auth.token(signed(auth)) }
    rejected("no say") { auth.token(signed(auth, FRIEND)) }
    rejected("no say") { auth.token(signed(auth, VISITOR, FRIEND)) }
  end

  def test_shared_accounts_need_enough_signers
    shared = account(master: 1, medium: 2, signers: { FRIEND.address => 1 })
    auth = server({ VISITOR.address => shared })
    rejected("More of the account's signers") { auth.token(signed(auth, VISITOR)) }
    assert auth.token(signed(auth, VISITOR, FRIEND))
    locked = server({ VISITOR.address => account(master: 0, signers: { FRIEND.address => 1 }) })
    rejected("no say") { locked.token(signed(locked, VISITOR)) }
    assert locked.token(signed(locked, FRIEND))
  end

  # Taking "I could not look" for "there is no such account" would let a master
  # key that was switched off sign in again.
  def test_a_network_failure_never_lets_anyone_in
    auth = server({ VISITOR.address => NetworkError.new("down") })
    assert_raises(NetworkError) { auth.token(signed(auth, VISITOR)) }
  end

  def test_the_servers_own_signature_never_counts_for_the_account
    auth = server({ VISITOR.address => account(master: 0, signers: { SERVER.address => 1 }) })
    rejected("did not sign") { auth.token(signed(auth)) }
  end

  def test_every_rule_of_a_challenge_is_checked
    now = Time.now.to_i
    assert_equal VISITOR.address, read(challenge).account.to_s
    rejected("could really run") { read(challenge(sequence: 41)) }
    rejected("did not sign") { read(challenge(by: FRIEND)) }
    rejected("not from") { read(challenge(from: FRIEND)) }
    rejected("not example.com") { read(challenge(name: "evil.example auth")) }
    rejected("another account") { read(challenge(source: FRIEND)) }
    rejected("name their account") { read(challenge(source: nil)) }
    rejected("48 bytes") { read(challenge(value: "short")) }
    rejected("expired") { read(challenge(valid_after: now - 600, valid_until: now - 1)) }
    rejected("not valid yet") { read(challenge(valid_after: now + 600, valid_until: now + 900)) }
    rejected("no time limit") { read(challenge(valid_until: 0)) }
    rejected("number as its memo") { read(challenge(memo: "text")) }
    rejected("data operations") { read(challenge { |t| t.payment(to: FRIEND, amount: "1", source: VISITOR) }) }
    rejected("not from the server") { read(challenge { |t| t.manage_data(name: "x", value: "y", source: VISITOR) }) }
    rejected("not auth.example.com") { read(challenge { |t| t.manage_data(name: "web_auth_domain", value: "evil.example", source: SERVER) }) }
    rejected("fee bump") { read(challenge.fee_bump(payer: SERVER, fee: 100).sign(SERVER)) }
    rejected("cannot be read") { read(Struct.new(:to_base64).new("AAAA")) }
  end

  def test_another_networks_challenge_is_refused
    text = server(network: Network::TESTNET).challenge(VISITOR)["transaction"]
    rejected("did not sign") { server.token(Transaction.from_base64(text).sign(VISITOR).to_base64) }
  end

  def test_tokens_cannot_be_forged
    require "jwt"
    auth = server
    good = { "iss" => "https://auth.example.com", "sub" => VISITOR.address, "iat" => Time.now.to_i, "exp" => Time.now.to_i + 60 }
    assert auth.verify(JWT.encode(good, SECRET, "HS256"))
    rejected("not valid") { auth.verify(JWT.encode(good, "f" * 32, "HS256")) }
    rejected("not valid") { auth.verify(JWT.encode(good, nil, "none")) }
    rejected("not valid") { auth.verify(JWT.encode(good.merge("iss" => "https://evil.example"), SECRET, "HS256")) }
    rejected("not valid") { auth.verify(JWT.encode(good.merge("exp" => 1), SECRET, "HS256")) }
    rejected("not valid") { auth.verify(JWT.encode(good.except("exp"), SECRET, "HS256")) }
    ["", "a.b.c", nil].each { |junk| rejected("not valid") { auth.verify(junk) } }
    assert_raises(InvalidInput) { server(token_secret: "short") }
  end

  def test_only_public_domains_are_looked_up
    web = Object.new
    def web.request(*) = raise("must not be asked")
    ["localhost", "127.0.0.1", "10.0.0.1", "[::1]", "a.com/x", "a.com:22", "user@a.com", "a.com\nb.com", "", nil].each do |domain|
      assert_raises(InvalidInput, domain.inspect) { StellarToml.fetch(domain, http: web) }
    end
    assert_raises(InvalidInput) { WebAuth::Visitor.new(endpoint: "http://example.com", signing_key: SERVER.address, home_domain: "example.com") }
  end
end
