# frozen_string_literal: true

module Results
  module PageFetching
    class Deadline
      def initialize(seconds)
        @expires_at = monotonic_now + seconds
      end

      def remaining
        [@expires_at - monotonic_now, 0].max
      end

      def check!
        raise FetchDeadlineExceeded, "Total page-fetch deadline exceeded" if remaining.zero?
      end

      private

      def monotonic_now
        Process.clock_gettime(Process::CLOCK_MONOTONIC)
      end
    end
  end
end
