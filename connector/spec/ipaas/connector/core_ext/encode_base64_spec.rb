require 'spec_helper'

describe IPaaS::Connector::CoreExt::EncodeBase64 do
  describe 'String#encode_base64' do
    it 'encodes the bytes of the text' do
      expect('äöü'.encode_base64).to eq('w6TDtsO8')
      expect("\xFF".b.encode_base64).to eq('/w==')
    end

    it 'adds no line breaks to long text' do
      expect(('x' * 60).encode_base64).to eq(Base64.strict_encode64('x' * 60))
      expect(('x' * 60).encode_base64.length).to eq(80)
    end
  end
end
