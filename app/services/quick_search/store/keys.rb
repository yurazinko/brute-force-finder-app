# frozen_string_literal: true

module QuickSearch
  class Store
    module Keys
      module_function

      def data(token) = "quick_search:v1:#{token}:data"

      def results(token) = "quick_search:v1:#{token}:results"

      def verification_done(token, url_hash) = "quick_search:v1:#{token}:verification:#{url_hash}"
    end
  end
end
