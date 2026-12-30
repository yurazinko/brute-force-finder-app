# frozen_string_literal: true

require "timeout"
require "uri"

module Results
  module PageFetching
    class Session
      TOTAL_DEADLINE_SECONDS = 45
      MAX_REDIRECTS = 8
      MAX_LOADING_RETRIES = 2
      LOADING_RETRY_DELAYS = [0.5, 1.0].freeze

      def initialize(url, sleeper: Kernel)
        @url = url
        @sleeper = sleeper
        @request_profile = RequestProfile.new
        @cookie_jar = CookieJar.new
        @request = build_request
        @result_builder = ResultBuilder.new(url: @url, request_profile: @request_profile)
        @navigator = build_navigator
      end

      def call
        @deadline = Deadline.new(TOTAL_DEADLINE_SECONDS)
        stream_result = Timeout.timeout(@deadline.remaining, FetchDeadlineExceeded) do
          fetch_page(Context.initial(@url, redirects: MAX_REDIRECTS, loading_retries: MAX_LOADING_RETRIES))
        end
        @result_builder.call(stream_result)
      rescue UnsafeUrlError, Addressable::URI::InvalidURIError, URI::InvalidURIError => e
        @result_builder.failure(e, permanent: true)
      rescue StandardError => e
        @result_builder.failure(e)
      end

      private

      def fetch_page(context)
        @deadline.check!
        uri = validated_uri(context.url)
        context = record_visit(context, uri)
        stream_result = request_page(uri, context)
        return stream_result if challenge?(stream_result)

        resolve_response(uri, stream_result, context)
      end

      def build_request
        Request.new(request_profile: @request_profile, cookie_jar: @cookie_jar, sleeper: @sleeper)
      end

      def build_navigator
        Navigator.new(
          request_profile: @request_profile,
          sleeper: @sleeper,
          max_redirects: MAX_REDIRECTS,
          max_loading_retries: MAX_LOADING_RETRIES
        )
      end

      def request_page(uri, context)
        @request.call(uri, referer: context.referer, no_cache: context.no_cache, deadline: @deadline)
      end

      def resolve_response(uri, stream_result, context)
        return follow_http_redirect(uri, stream_result, context) if http_redirect?(stream_result)

        navigation = navigation_for(stream_result)
        return follow_redirect_target(uri, navigation, context) if navigation
        return retry_loading(stream_result, context) if loading?(stream_result)

        stream_result
      end

      def navigation_for(stream_result)
        NavigationDetector.call(
          stream_result.body,
          refresh_header: response_header(stream_result, "refresh")
        )
      end

      def challenge?(stream_result)
        ChallengeDetector.reason(stream_result.response, stream_result.body).present?
      end

      def follow_http_redirect(uri, stream_result, context)
        navigation = NavigationDetector::Navigation.new(
          url: response_header(stream_result, "location"),
          delay: 0,
          source: :http
        )
        follow_redirect_target(uri, navigation, context)
      end

      def follow_redirect_target(uri, navigation, context)
        next_context = @navigator.call(
          source_uri: uri,
          navigation: navigation,
          context: context,
          deadline: @deadline
        )
        fetch_page(next_context)
      end

      def retry_loading(stream_result, context)
        return loading_exhausted(stream_result) unless context.loading_retries_remaining.positive?

        retry_index = MAX_LOADING_RETRIES - context.loading_retries_remaining
        delay = LOADING_RETRY_DELAYS.fetch(retry_index)
        @result_builder.log_status("Temporary loading page; retrying", stream_result.response)
        @sleeper.sleep([delay, @deadline.remaining].min)
        fetch_page(context.retry_loading)
      end

      def loading_exhausted(stream_result)
        @result_builder.log_status("Page remained in loading state after retries", stream_result.response)
        Request::Result.new(body: nil, response: stream_result.response, truncated: false)
      end

      def loading?(stream_result)
        response = stream_result.response
        return true if response&.code.to_i == 202
        return true if response&.code.to_i.between?(200, 299) && stream_result.body.to_s.blank?

        LoadingDetector.call(
          stream_result.body,
          content_type: response_header(stream_result, "content-type")
        )
      end

      def http_redirect?(stream_result)
        response = stream_result.response
        response && response.code.to_i.in?([301, 302, 303, 307, 308]) &&
          response_header(stream_result, "location").present?
      end

      def response_header(stream_result, name)
        ResponseHeader.read(stream_result.response, name)
      end

      def validated_uri(url)
        raise UnsafeUrlError, "SSRF blocked: unsafe URL destination (#{url})" unless SafeUrlValidator.safe?(url)

        URI.parse(Addressable::URI.parse(url).normalize.to_s)
      end

      def record_visit(context, uri)
        return context if context.retrying

        key = redirect_loop_key(uri)
        raise "Redirect loop detected at #{uri.host}" if context.visited_urls.include?(key)

        context.with(visited_urls: context.visited_urls + [key])
      end

      def redirect_loop_key(uri)
        normalized = Addressable::URI.parse(uri.to_s).normalize
        normalized.fragment = nil
        normalized.to_s
      end
    end
  end
end
