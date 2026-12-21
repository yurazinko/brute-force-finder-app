# frozen_string_literal: true

module ApplicationHelper
  include Pagy::Method

  def safe_redirect_path(path, fallback:)
    return fallback if path.blank?

    uri = URI.parse(path)
    return fallback unless safe_relative_path?(uri)

    Rails.application.routes.recognize_path(uri.path)
    path
  rescue StandardError
    fallback
  end

  def safe_back_path(fallback: root_path, exclude_paths: [])
    referer = request.referer
    return fallback if referer.blank?

    referer_uri = URI.parse(referer)
    return fallback unless internal_referer?(referer_uri)

    referer_path = referer_uri.path.presence || "/"
    return fallback if excluded_referer?(referer_path, exclude_paths)

    build_referer_url(referer_path, referer_uri.query)
  rescue URI::InvalidURIError
    fallback
  end

  private

  def safe_relative_path?(uri)
    return false if uri.host.present? || uri.scheme.present? || uri.userinfo.present?

    relative_path?(uri.path)
  end

  def relative_path?(path)
    path&.start_with?("/") && !path.start_with?("//")
  end

  def internal_referer?(uri)
    uri.host.blank? ? relative_referer?(uri) : same_origin_referer?(uri)
  end

  def relative_referer?(uri)
    uri.scheme.blank? && relative_path?(uri.path)
  end

  def same_origin_referer?(uri)
    uri.scheme == request.scheme && uri.host == request.host && uri.port == request.port
  end

  def excluded_referer?(referer_path, exclude_paths)
    return true if referer_path == request.path

    excluded_paths = Array(exclude_paths).filter_map { |path| URI.parse(path).path }
    excluded_paths.include?(referer_path)
  end

  def build_referer_url(referer_path, query)
    query.present? ? "#{referer_path}?#{query}" : referer_path
  end
end
