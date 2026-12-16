# frozen_string_literal: true

module Flightdeck
  # Progress counts are injected so a page of unfinished batches does not each
  # fire their own live counter queries.
  class BatchRow
    attr_reader :batch, :pending_jobs, :completed_jobs, :failed_jobs

    def initialize(batch:, pending_jobs:, completed_jobs:, failed_jobs:)
      @batch = batch
      @pending_jobs = pending_jobs
      @completed_jobs = completed_jobs
      @failed_jobs = failed_jobs
    end

    delegate :id, :description, :total_jobs, :enqueued_at, :finished_at,
             :failed_at, :created_at, :active_job_batch_id, :status, to: :batch

    def title
      description.presence || "Batch ##{id}"
    end

    MIN_VISIBLE_SHARE = 0.5

    def completed_share
      return 0.0 unless completed_jobs.positive? && total_jobs.to_i.positive?

      reserved = (failed_jobs.positive? ? MIN_VISIBLE_SHARE : 0.0) +
                 (pending_jobs.positive? ? MIN_VISIBLE_SHARE : 0.0)
      [ [ share(completed_jobs), MIN_VISIBLE_SHARE ].max, 100.0 - reserved ].min.round(2)
    end

    def failed_share
      return 0.0 unless failed_jobs.positive? && total_jobs.to_i.positive?

      reserved = pending_jobs.positive? ? MIN_VISIBLE_SHARE : 0.0
      remaining = (100.0 - completed_share - reserved).round(2)
      [ [ share(failed_jobs), MIN_VISIBLE_SHARE ].max, remaining ].min.round(2)
    end

    private
      def share(count)
        return 0.0 if total_jobs.to_i.zero?

        [ (count.to_f / total_jobs * 100).round(2), 100.0 ].min
      end
  end
end
