require 'spec_helper'

describe IPaaS::Job::LogText do
  describe '.line' do
    it 'writes a Hash or an Array as its JSON text, its raw bytes cut before the first byte that is not UTF-8' do
      expect(described_class.line({ 'attachment' => "M\xFCller \x80".b, 'count' => 2**70 }))
        .to eq('{"attachment":"M","count":1180591620717411303424}')
      expect(described_class.line(['Müller'.encode('ISO-8859-1'), nil])).to eq('["Müller",null]')
    end

    it 'writes anything else as its text in UTF-8' do
      expect([true, 5, nil, "M\xFCller \x80".b, RuntimeError.new('Failed')].map { |value| described_class.line(value) })
        .to eq(['true', '5', '', 'M', 'Failed'])
    end
  end

  describe '.utf8' do
    it 'turns Windows-1252 text into the same text in UTF-8' do
      text = described_class.utf8('Müller €'.encode('Windows-1252'))

      expect([text, text.encoding]).to eq(['Müller €', Encoding::UTF_8])
    end

    it 'relabels raw bytes that are UTF-8 text' do
      text = described_class.utf8('Müller €'.b)

      expect([text, text.encoding]).to eq(['Müller €', Encoding::UTF_8])
    end

    it 'keeps only the text before the first byte that is not UTF-8' do
      line = "Action error => IPaaS::Job::FailJob: Response was not valid JSON: '%PDF-1.7\n%\xE2\xE3\xCF\xD3'".b

      expect(described_class.utf8(line))
        .to eq("Action error => IPaaS::Job::FailJob: Response was not valid JSON: '%PDF-1.7\n%")
      expect(described_class.utf8("\x89PNG\r\n\x1A\n".b)).to eq('')
    end

    it 'replaces a broken byte in text that is not raw bytes' do
      expect(described_class.utf8("Müller \xFC ok")).to eq("Müller \uFFFD ok")
      expect(described_class.utf8("ok \xA4".dup.force_encoding('EUC-JP'))).to eq("ok \uFFFD")
      expect(described_class.utf8("Pr\x81fung \x80".dup.force_encoding('Windows-1252'))).to eq("Pr\uFFFDfung €")
    end

    it 'translates the keys and values of a hash and the items of an array' do
      value = { 'body' => ["M\xFCller \x80".b, 'Müller'.encode('ISO-8859-1')], 'Größe'.encode('ISO-8859-1') => 1 }

      expect(described_class.utf8(value)).to eq({ 'body' => %w[M Müller], 'Größe' => 1 })
    end

    it 'turns an exception into its message text' do
      expect(described_class.utf8({ error: RuntimeError.new("Parse failed: M\xFCller") }))
        .to eq({ error: "Parse failed: M\uFFFDller" })
    end

    it 'returns values that are not text as they are' do
      expect(described_class.utf8([1, nil, :post])).to eq([1, nil, :post])
    end

    it 'leaves the original string untouched' do
      text = 'Müller €'.encode('Windows-1252')
      bytes = "M\xFCller \x80".b
      described_class.utf8(text)
      described_class.utf8(bytes)

      expect([text.encoding, bytes.encoding, text.unpack1('H*'), bytes.unpack1('H*')])
        .to eq([Encoding::Windows_1252, Encoding::BINARY, '4dfc6c6c65722080', '4dfc6c6c65722080'])
    end
  end
end
