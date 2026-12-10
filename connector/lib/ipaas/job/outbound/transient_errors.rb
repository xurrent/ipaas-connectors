module IPaaS
  module Job
    module Outbound
      module TransientErrors
        extend ActiveSupport::Concern
        extend IPaaS::Connector::Common::ProcRules::ProcSafe

        UNSENT_REQUEST = /\A(?:Failed to open TCP connection|Net::OpenTimeout\z)/
        CUT_HANDSHAKE  = Regexp.union(
          /\ASSL_connect\s(?:SYSCALL\s|.*:\s(?:unexpected\seof\swhile\sreading|tlsv1\salert\sinternal\serror))/,
          /-\sSSL_connect/
        ).freeze
        TLS_HANDSHAKE = /SSL_connect/

        proc_safe :http_network_error?, :http_request_unsent?, :http_tls_refused?

        def http_network_error?(error)
          case error
          when Faraday::TimeoutError, Faraday::ConnectionFailed, Faraday::SSLError then true
          else false
          end
        end

        def http_request_unsent?(error)
          http_network_error?(error) && TransientErrors.unsent_message?(error)
        end

        def http_tls_refused?(error)
          error.is_a?(Exception) && TLS_HANDSHAKE.match?(error.message.to_s) &&
            !TransientErrors.unsent_message?(error)
        end

        def self.unsent_message?(error)
          message = error.message.to_s
          UNSENT_REQUEST.match?(message) || CUT_HANDSHAKE.match?(message)
        end
      end
    end
  end
end

IPaaS::Job::Context.extension(IPaaS::Job::Outbound::TransientErrors)
