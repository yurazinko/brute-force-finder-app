# frozen_string_literal: true

module Results
  class ResponseHeader
    def self.read(response, name)
      return if response.equal?(nil)

      headers = response.respond_to?(:headers) ? response.headers : response
      return if headers.equal?(nil)

      value = indexed_value(headers, name)
      value = enumerated_value(headers, name) if value.nil?
      normalize(value)
    end

    def self.indexed_value(headers, name)
      return unless headers.respond_to?(:[])

      [name, name.downcase, name.upcase].each do |candidate|
        value = headers[candidate]
        return value unless value.nil?
      end

      nil
    end
    private_class_method :indexed_value

    def self.enumerated_value(headers, name)
      return unless headers.respond_to?(:each_pair)

      pair = headers.each_pair.find { |key, _value| key.to_s.casecmp?(name) }
      pair&.last
    end
    private_class_method :enumerated_value

    def self.normalize(value)
      value = value.first if value.is_a?(Array)
      value
    end
    private_class_method :normalize
  end
end
