# frozen_string_literal: true

module Results
  module PageFetching
    Context = Struct.new(
      :url,
      :redirects_remaining,
      :referer,
      :loading_retries_remaining,
      :visited_urls,
      :no_cache,
      :retrying,
      keyword_init: true
    ) do
      def self.initial(url, redirects:, loading_retries:)
        new(
          url: url,
          redirects_remaining: redirects,
          loading_retries_remaining: loading_retries,
          visited_urls: [],
          no_cache: false,
          retrying: false
        )
      end

      def with(**attributes)
        self.class.new(**to_h, **attributes)
      end

      def redirected(url:, referer:, max_loading_retries:)
        with(
          url: url,
          referer: referer,
          redirects_remaining: redirects_remaining - 1,
          loading_retries_remaining: max_loading_retries,
          no_cache: false,
          retrying: false
        )
      end

      def retry_loading
        with(
          loading_retries_remaining: loading_retries_remaining - 1,
          no_cache: true,
          retrying: true
        )
      end
    end
  end
end
