# frozen_string_literal: true

class DataExportDownloadsController < ApplicationController
  include ActionController::Live

  before_action :authenticate_user!

  def show
    return head :not_found unless current_user.data_export.attached?

    blob = current_user.data_export.blob
    return head :not_found if expired_export?(blob)

    prepare_download_response(blob)
  end

  private

  def expired_export?(blob)
    return false unless blob.created_at < 1.hour.ago

    blob.purge_later
    true
  end

  def prepare_download_response(blob)
    response.headers["Cache-Control"] = "private, no-store"
    response.headers["X-Content-Type-Options"] = "nosniff"
    # The blob's stored byte size is authoritative. Supplying it lets the
    # browser detect completion without relying on connection-close semantics.
    response.headers["Content-Length"] = blob.byte_size.to_s

    send_stream(
      filename: blob.filename.sanitized,
      type: blob.content_type.presence || "application/octet-stream",
      disposition: "attachment"
    ) do |stream|
      blob.download { |chunk| stream.write(chunk) }
    end
  end
end
