# frozen_string_literal: true

module Results
  class PageLoadStateDetector
    Navigation = PageFetching::NavigationDetector::Navigation
    MAX_META_REFRESH_DELAY = PageFetching::NavigationDetector::MAX_META_REFRESH_DELAY
    MAX_LOADING_TEXT_LENGTH = PageFetching::LoadingDetector::MAX_LOADING_TEXT_LENGTH
    LOADING_PHRASES = PageFetching::LoadingDetector::LOADING_PHRASES
    LOADER_IDENTIFIER = PageFetching::LoadingDetector::LOADER_IDENTIFIER
    APP_ROOT_IDENTIFIER = PageFetching::LoadingDetector::APP_ROOT_IDENTIFIER
    JAVASCRIPT_REDIRECT_PATTERNS = PageFetching::NavigationDetector::JAVASCRIPT_REDIRECT_PATTERNS

    def initialize(body, refresh_header: nil, content_type: nil)
      @body = body
      @refresh_header = refresh_header
      @content_type = content_type
    end

    def navigation
      self.class.navigation(@body, refresh_header: @refresh_header)
    end

    def loading?
      self.class.loading?(@body, content_type: @content_type)
    end

    def self.navigation(body, refresh_header: nil)
      PageFetching::NavigationDetector.call(body, refresh_header: refresh_header)
    end

    def self.loading?(body, content_type: nil)
      PageFetching::LoadingDetector.call(body, content_type: content_type)
    end
  end
end
