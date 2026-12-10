module IPaaS
  module Connector
    module CoreExt
      module EncodeBase64
        def encode_base64
          Base64.strict_encode64(self)
        end
      end
    end
  end
end

String.include(IPaaS::Connector::CoreExt::EncodeBase64)
