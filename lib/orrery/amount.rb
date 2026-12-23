# frozen_string_literal: true

module Orrery
  # Exact amounts. Stellar counts money in whole units of 0.0000001, called
  # stroops. Floats are refused, because they cannot hold most decimals exactly.
  module Amount
    MAX = 2**63 - 1

    class << self
      # @param value [String, Integer, Rational, BigDecimal] such as "10.5"
      # @return [Integer] stroops, or units of another size when decimals is given
      def to_units(value, decimals: 7)
        if value.is_a?(Float)
          raise InvalidInput, "Write #{value} as text, like \"#{value}\". Floats lose small amounts of money."
        end

        units = parse(value) * (10**decimals)
        raise InvalidInput, "#{value} has more than #{decimals} decimal places" unless units.denominator == 1

        units.numerator
      end

      # Stroops for a payment or offer: never negative, never above the limit.
      def stroops(value)
        units = to_units(value)
        raise InvalidInput, "#{value} is below zero" if units.negative?
        raise InvalidInput, "#{value} is more than Stellar can hold" if units > MAX

        units
      end

      # @return [String] such as "10.5"
      def format(units, decimals: 7)
        return units.to_s if decimals.zero?

        whole, part = units.abs.divmod(10**decimals)
        fraction = part.to_s.rjust(decimals, "0").sub(/0+\z/, "")
        "#{"-" if units.negative?}#{whole}#{".#{fraction}" unless fraction.empty?}"
      end

      # A price as the closest fraction Stellar can store.
      def price(value)
        raise InvalidInput, "Write the price as text, like \"0.25\"" if value.is_a?(Float)

        exact = parse(value)
        raise InvalidInput, "A price must be above zero" unless exact.positive?

        XDR::Price.new(**fraction(exact))
      end

      private

      def parse(value)
        case value
        when String
          raise InvalidInput, "#{value.inspect} is not a number" unless value.match?(/\A-?\d{1,60}(\.\d{1,60})?\z/)

          value.to_r
        when Integer, Rational then value.to_r
        else
          return value.to_r if defined?(::BigDecimal) && value.is_a?(::BigDecimal)

          raise InvalidInput, "#{value.inspect} is not an amount"
        end
      end

      # Continued fractions give the best fit whose parts stay within 32 bits.
      def fraction(exact)
        limit = 2**31 - 1
        return { n: exact.numerator, d: exact.denominator } if [exact.numerator, exact.denominator].max <= limit

        previous = [0, 1]
        current = [1, 0]
        rest = exact
        loop do
          whole = rest.floor
          following = [whole * current[0] + previous[0], whole * current[1] + previous[1]]
          break if following.max > limit

          previous = current
          current = following
          break if rest == whole

          rest = 1 / (rest - whole)
        end
        raise InvalidInput, "That price is too large or too small for Stellar" if current.min.zero?

        { n: current[0], d: current[1] }
      end
    end
  end
end
